#!/usr/bin/env python3
"""Turn SoccerTrack v2 MOT annotations into a COCO detection dataset for YOLOX.

SoccerTrack v2 (CC BY 4.0, https://atomscott.github.io/SoccerTrack-v2/) ships, per match, a
~4 minute panoramic clip (4096x1080, 25 fps) with MOT-style boxes. Two layouts are accepted:
    Hugging Face layout: mot/<match>.txt  +  mot/clips/<match>.mp4
        frame, id, left, top, width, height, -1, -1, -1, -1      (frame is 0-based)
    MOTChallenge layout: mot/<match>/gt/gt.txt  +  videos/<match>*.mp4
        frame, id, left, top, width, height, conf, class, visibility   (frame is 1-based)
A visibility of -1 means "not given" and is kept.

The videos are very wide, so each sampled frame is cut into overlapping tiles about the size
of an iPhone wide shot. A box is kept in a tile when its centre is inside the tile; it is then
clipped to the tile. All SoccerTrack boxes are labelled "player" (category 0) unless
--class-map says otherwise, because roles are not in the MOT files.

Example:
    python ml/prepare_soccertrack.py --root data/SoccerTrack-v2 --matches 117092 117093 \
        --out datasets/football --split train --every 25 --tile-width 1920
Attribution (required by CC BY 4.0) is written to <out>/ATTRIBUTION.txt.
"""
import argparse
import json
import os
from collections import defaultdict

import cv2

CATEGORIES = [{"id": i, "name": n} for i, n in enumerate(("player", "goalkeeper", "referee", "ball"))]


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", required=True, help="SoccerTrack-v2 data folder (has videos/ and mot/)")
    p.add_argument("--matches", nargs="+", required=True, help="match ids that have mot/<id>/gt/gt.txt")
    p.add_argument("--out", required=True)
    p.add_argument("--split", choices=["train", "val"], default="train")
    p.add_argument("--every", type=int, default=25, help="keep one frame in N (25 = 1 per second at 25 fps)")
    p.add_argument("--tile-width", type=int, default=1920)
    p.add_argument("--overlap", type=float, default=0.2)
    p.add_argument("--min-visibility", type=float, default=0.3)
    p.add_argument("--class-map", default="", help="MOT class id to category, e.g. '1:0,2:3'")
    return p.parse_args()


def find_sources(root, match):
    flat_gt = os.path.join(root, "mot", f"{match}.txt")
    flat_vid = os.path.join(root, "mot", "clips", f"{match}.mp4")
    if os.path.exists(flat_gt) and os.path.exists(flat_vid):
        return flat_gt, flat_vid, 1  # 0-based frames -> add 1 to match the 1-based reader
    return os.path.join(root, "mot", str(match), "gt", "gt.txt"), find_video(root, match), 0


def find_video(root, match):
    vids = sorted(f for f in os.listdir(os.path.join(root, "videos")) if f.startswith(str(match)) and f.endswith(".mp4"))
    if not vids:
        raise SystemExit(f"no video for match {match} in {root}/videos")
    return os.path.join(root, "videos", vids[0])


def load_gt(path, min_vis, class_map, frame_offset=0):
    boxes = defaultdict(list)
    with open(path) as f:
        for line in f:
            v = line.strip().split(",")
            if len(v) < 6:
                continue
            frame = int(float(v[0])) + frame_offset
            l, t, w, h = map(float, v[2:6])
            cls = int(float(v[7])) if len(v) > 7 and float(v[7]) >= 0 else 1
            vis = float(v[8]) if len(v) > 8 else 1.0
            if vis < 0:
                vis = 1.0  # -1 = not given
            if vis < min_vis or w <= 1 or h <= 1:
                continue
            boxes[frame].append((l, t, w, h, class_map.get(cls, 0)))
    return boxes


def tiles(width, tile_w, overlap):
    if width <= tile_w:
        return [0]
    step = int(tile_w * (1 - overlap))
    xs = list(range(0, width - tile_w, step)) + [width - tile_w]
    return sorted(set(xs))


def main():
    a = parse_args()
    class_map = {int(k): int(v) for k, v in (kv.split(":") for kv in a.class_map.split(",") if kv)}
    img_dir = os.path.join(a.out, f"{a.split}2017")
    ann_dir = os.path.join(a.out, "annotations")
    os.makedirs(img_dir, exist_ok=True)
    os.makedirs(ann_dir, exist_ok=True)
    ann_path = os.path.join(ann_dir, f"instances_{a.split}2017.json")
    coco = {"images": [], "annotations": [], "categories": CATEGORIES}
    if os.path.exists(ann_path):
        with open(ann_path) as f:
            coco = json.load(f)
    img_id = max([i["id"] for i in coco["images"]], default=0)
    ann_id = max([x["id"] for x in coco["annotations"]], default=0)

    for match in a.matches:
        gt_path, video_path, offset = find_sources(a.root, match)
        gt = load_gt(gt_path, a.min_visibility, class_map, offset)
        cap = cv2.VideoCapture(video_path)
        frame_no, kept = 0, 0
        while True:
            ok, img = cap.read()
            if not ok:
                break
            frame_no += 1
            if frame_no % a.every or frame_no not in gt:
                continue
            H, W = img.shape[:2]
            th = min(H, int(round(a.tile_width * 9 / 16)))
            ys = tiles(H, th, a.overlap)
            for x0 in tiles(W, a.tile_width, a.overlap):
                for y0 in ys:
                    x1, y1 = x0 + min(a.tile_width, W), y0 + th
                    inside = [b for b in gt[frame_no] if x0 <= b[0] + b[2] / 2 < x1 and y0 <= b[1] + b[3] / 2 < y1]
                    if not inside:
                        continue
                    img_id += 1
                    name = f"st_{match}_{frame_no:06d}_{x0}_{y0}.jpg"
                    cv2.imwrite(os.path.join(img_dir, name), img[y0:y1, x0:x1], [cv2.IMWRITE_JPEG_QUALITY, 92])
                    coco["images"].append({"id": img_id, "file_name": name, "width": x1 - x0, "height": y1 - y0})
                    for l, t, w, h, cat in inside:
                        cl, ct_ = max(l, x0), max(t, y0)
                        cr, cb = min(l + w, x1), min(t + h, y1)
                        ann_id += 1
                        coco["annotations"].append({
                            "id": ann_id, "image_id": img_id, "category_id": cat,
                            "bbox": [cl - x0, ct_ - y0, cr - cl, cb - ct_],
                            "area": (cr - cl) * (cb - ct_), "iscrowd": 0})
                    kept += 1
        cap.release()
        print(f"match {match}: {kept} tiles")

    with open(ann_path, "w") as f:
        json.dump(coco, f)
    with open(os.path.join(a.out, "ATTRIBUTION.txt"), "a") as f:
        f.write("SoccerTrack v2, Atom Scott et al., CC BY 4.0, https://atomscott.github.io/SoccerTrack-v2/ "
                f"(matches {' '.join(map(str, a.matches))}, {a.split})\n")
    print(f"wrote {ann_path}: {len(coco['images'])} images, {len(coco['annotations'])} boxes")


if __name__ == "__main__":
    main()
