#!/usr/bin/env python3
"""Turn TeamTrack soccer annotations into a COCO detection dataset for YOLOX.

TeamTrack (https://atomscott.github.io/TeamTrack) ships 30-second clips with one CSV each, in
SportsLabKit format (Kaggle folder teamtrack/soccer_side/<split>/{annotations,videos}/<sequence>):
    row 1 TeamID (0, 1 or BALL), row 2 PlayerID, row 3 Attributes (bb_height, bb_left, bb_top,
    bb_width), row 4 "frame", then one row per frame (1-based). An empty cell means no box.

Team 0/1 boxes become "player" (category 0; the files do not mark goalkeepers or referees) and
BALL boxes become "ball" (category 3). Frames are cut into overlapping tiles exactly as in
prepare_soccertrack.py: a box is kept when its centre is inside the tile, then clipped to it.

Example:
    python ml/prepare_teamtrack.py --root ~/data/TeamTrack/soccer_side --list
    python ml/prepare_teamtrack.py --root ~/data/TeamTrack/soccer_side \
        --exclude F_20220220_1_1950_1980 --out ~/data/football --split train
    python ml/prepare_teamtrack.py --root ~/data/TeamTrack/soccer_side \
        --sequences F_20220220_1_1950_1980 --out ~/data/football --split val --every 50
Attribution is written to <out>/ATTRIBUTION.txt.
"""
import argparse
import csv
import glob
import json
import os

import cv2

from prepare_soccertrack import CATEGORIES, tiles

PLAYER, BALL = 0, 3
ATTRIBUTION = "TeamTrack, Atom Scott et al., MIT licence (Kaggle dataset page)"


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", required=True, help="soccer_side folder (has train/, val/ and test/)")
    p.add_argument("--sequences", nargs="+", default=[], help="sequence names (default: all)")
    p.add_argument("--exclude", nargs="+", default=[], help="sequence names to leave out")
    p.add_argument("--list", action="store_true", help="list the sequences and stop")
    p.add_argument("--out")
    p.add_argument("--split", choices=["train", "val"], default="train")
    p.add_argument("--every", type=int, default=25, help="keep one frame in N (25 = 1 per second at 25 fps)")
    p.add_argument("--tile-width", type=int, default=1920)
    p.add_argument("--overlap", type=float, default=0.2)
    return p.parse_args()


def find_sequences(root):
    """Sequence name to (csv, video), for clips that have both."""
    found = {}
    for ann in sorted(glob.glob(os.path.join(root, "*", "annotations", "*.csv"))):
        name = os.path.splitext(os.path.basename(ann))[0]
        video = os.path.join(os.path.dirname(os.path.dirname(ann)), "videos", name + ".mp4")
        if os.path.exists(video):
            found[name] = (ann, video)
        else:
            print(f"skipping {name}: no video")
    return found


def load_gt(path):
    """Frame number to [(left, top, width, height, category)]."""
    with open(path, newline="") as f:
        rows = list(csv.reader(f))
    heads = [r[0] for r in rows[:4]]
    if heads != ["TeamID", "PlayerID", "Attributes", "frame"]:
        raise SystemExit(f"unexpected header in {path}: {heads}")
    columns = {}
    for i, (team, player, attr) in enumerate(zip(*(r[1:] for r in rows[:3])), start=1):
        columns.setdefault((team, player), {})[attr] = i
    boxes = {}
    for r in rows[4:]:
        found = []
        for (team, _), c in columns.items():
            v = [r[c[a]] for a in ("bb_left", "bb_top", "bb_width", "bb_height")]
            if "" in v:
                continue
            l, t, w, h = map(float, v)
            if w <= 1 or h <= 1:
                continue
            found.append((l, t, w, h, BALL if team.upper() == "BALL" else PLAYER))
        boxes[int(float(r[0]))] = found
    return boxes


def main():
    a = parse_args()
    found = find_sequences(a.root)
    if a.list:
        print("\n".join(found))
        return
    if not a.out:
        raise SystemExit("--out is required")
    missing = [s for s in a.sequences + a.exclude if s not in found]
    if missing:
        raise SystemExit(f"unknown sequences: {' '.join(missing)}")
    names = [s for s in (a.sequences or found) if s not in a.exclude]

    img_dir = os.path.join(a.out, f"{a.split}2017")
    ann_dir = os.path.join(a.out, "annotations")
    os.makedirs(img_dir, exist_ok=True)
    os.makedirs(ann_dir, exist_ok=True)
    ann_path = os.path.join(ann_dir, f"instances_{a.split}2017.json")
    coco = {"images": [], "annotations": [], "categories": CATEGORIES}
    if os.path.exists(ann_path):
        with open(ann_path) as f:
            coco = json.load(f)
    done = {i["file_name"] for i in coco["images"]}
    img_id = max([i["id"] for i in coco["images"]], default=0)
    ann_id = max([x["id"] for x in coco["annotations"]], default=0)

    for seq in names:
        gt = load_gt(found[seq][0])
        cap = cv2.VideoCapture(found[seq][1])
        frame_no, kept = 0, 0
        while cap.grab():
            frame_no += 1
            if frame_no % a.every or not gt.get(frame_no):
                continue
            ok, img = cap.retrieve()
            if not ok:
                break
            H, W = img.shape[:2]
            th = min(H, int(round(a.tile_width * 9 / 16)))
            for x0 in tiles(W, a.tile_width, a.overlap):
                for y0 in tiles(H, th, a.overlap):
                    x1, y1 = x0 + min(a.tile_width, W), y0 + th
                    inside = [b for b in gt[frame_no] if x0 <= b[0] + b[2] / 2 < x1 and y0 <= b[1] + b[3] / 2 < y1]
                    name = f"tt_{seq}_{frame_no:06d}_{x0}_{y0}.jpg"
                    if not inside or name in done:
                        continue
                    img_id += 1
                    cv2.imwrite(os.path.join(img_dir, name), img[y0:y1, x0:x1], [cv2.IMWRITE_JPEG_QUALITY, 92])
                    coco["images"].append({"id": img_id, "file_name": name, "width": x1 - x0, "height": y1 - y0})
                    for l, t, w, h, cat in inside:
                        cl, ct = max(l, x0), max(t, y0)
                        cr, cb = min(l + w, x1), min(t + h, y1)
                        ann_id += 1
                        coco["annotations"].append({
                            "id": ann_id, "image_id": img_id, "category_id": cat,
                            "bbox": [cl - x0, ct - y0, cr - cl, cb - ct],
                            "area": (cr - cl) * (cb - ct), "iscrowd": 0})
                    kept += 1
        cap.release()
        print(f"{seq}: {frame_no} frames, {kept} tiles", flush=True)

    with open(ann_path, "w") as f:
        json.dump(coco, f)
    with open(os.path.join(a.out, "ATTRIBUTION.txt"), "a") as f:
        f.write(f"{ATTRIBUTION} (https://atomscott.github.io/TeamTrack, {len(names)} sequences, {a.split})\n")
    print(f"wrote {ann_path}: {len(coco['images'])} images, {len(coco['annotations'])} boxes")


if __name__ == "__main__":
    main()
