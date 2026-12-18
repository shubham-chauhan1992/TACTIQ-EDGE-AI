#!/usr/bin/env python3
"""Add machine-made player boxes to the box2boxcam ball dataset and write it as COCO.

box2boxcam (CC BY 4.0) labels only the ball, so training on it as it is would teach the detector
to ignore players. This script finds people with a stock COCO YOLOX model (Apache-2.0) and
combines them with the dataset's own ball labels:
    person -> "player" (category 0, machine-made), ball -> "ball" (category 3, real labels).
Goalkeepers, referees, coaches and spectators that the model finds all become "player".

Keep box2boxcam's test split out of training: convert it to a separate folder for evaluation.

Example (run from the YOLOX folder, which holds the weights):
    python ~/tactiq/ml/pseudo_label_players.py --root ~/data/box2boxcam --source-split train \
        --out ~/data/football_b2b --split train --model yolox-x --ckpt yolox_x.pth
    python ~/tactiq/ml/pseudo_label_players.py --root ~/data/box2boxcam --source-split test \
        --out ~/data/football_b2b_val --split val --model yolox-x --ckpt yolox_x.pth
"""
import argparse
import glob
import json
import os
import shutil

import cv2
import torch
from yolox.data.data_augment import preproc
from yolox.exp import get_exp
from yolox.utils import postprocess

from prepare_soccertrack import CATEGORIES

PLAYER, BALL, COCO_PERSON = 0, 3, 0
ATTRIBUTION = ("box2boxcam football ball detection dataset, Totorotibo84, CC BY 4.0, "
               "https://huggingface.co/datasets/Totorotibo84/box2boxcam-football-ball-detection-dataset")


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", required=True, help="box2boxcam folder (has images/ and labels/)")
    p.add_argument("--source-split", choices=["train", "val", "test"], required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--split", choices=["train", "val"], required=True)
    p.add_argument("--prefix", default="b2b_")
    p.add_argument("--model", default="yolox-x", help="stock YOLOX model name")
    p.add_argument("--ckpt", default="yolox_x.pth", help="its COCO weights")
    p.add_argument("--size", type=int, default=1280, help="inference size in pixels")
    p.add_argument("--conf", type=float, default=0.5)
    p.add_argument("--nms", type=float, default=0.5)
    p.add_argument("--min-height", type=float, default=12, help="drop people shorter than this, in image pixels")
    return p.parse_args()


def find_people(model, img, a):
    """[(left, top, right, bottom)] of confident people, clipped to the image."""
    x, ratio = preproc(img, (a.size, a.size))
    with torch.no_grad():
        out = postprocess(model(torch.from_numpy(x)[None].cuda().float()), 80, a.conf, a.nms)[0]
    if out is None:
        return []
    h, w = img.shape[:2]
    people = []
    for l, t, r, b, _, _, cls in out.cpu().tolist():
        if int(cls) != COCO_PERSON:
            continue
        l, r = (min(max(v / ratio, 0), w) for v in (l, r))
        t, b = (min(max(v / ratio, 0), h) for v in (t, b))
        if b - t >= a.min_height and r - l > 1:
            people.append((l, t, r, b))
    return people


def upright(model, img, a):
    """(quarter turns anticlockwise, image, people). Some portrait clips are stored sideways, so for
    portrait images try both turns and keep the one that shows the most standing (taller than wide)
    people. Landscape images, and portrait ones with nobody standing in any direction, are left alone."""
    best = (0, img, find_people(model, img, a))
    if img.shape[0] <= img.shape[1]:
        return best

    def standing(people):
        return sum((b - t > r - l) - (b - t < r - l) for l, t, r, b in people)

    for turns, code in ((1, cv2.ROTATE_90_COUNTERCLOCKWISE), (3, cv2.ROTATE_90_CLOCKWISE)):
        turned = cv2.rotate(img, code)
        people = find_people(model, turned, a)
        if standing(people) > max(standing(best[2]), 0):
            best = (turns, turned, people)
    return best


def turn_box(box, turns, w, h):
    """Move a box along with an image of original size w x h."""
    l, t, r, b = box
    if turns == 1:
        return t, w - r, b, w - l
    if turns == 3:
        return h - b, l, h - t, r
    return box


def read_balls(path, w, h):
    balls = []
    with open(path) as f:
        for line in f:
            if line.strip():
                cx, cy, bw, bh = map(float, line.split()[1:5])
                balls.append(((cx - bw / 2) * w, (cy - bh / 2) * h, (cx + bw / 2) * w, (cy + bh / 2) * h))
    return balls


def main():
    a = parse_args()
    model = get_exp(None, a.model).get_model().cuda().eval()
    model.load_state_dict(torch.load(a.ckpt, map_location="cpu", weights_only=False)["model"])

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

    added = players = balls = turned = 0
    files = sorted(glob.glob(os.path.join(a.root, "images", a.source_split, "*.jpg")))
    for n, path in enumerate(files, start=1):
        stem = os.path.splitext(os.path.basename(path))[0]
        name = f"{a.prefix}{stem}.jpg"
        if name in done:
            continue
        img = cv2.imread(path)
        h, w = img.shape[:2]
        ball = read_balls(os.path.join(a.root, "labels", a.source_split, stem + ".txt"), w, h)
        turns, img, people = upright(model, img, a)
        if turns:
            ball = [turn_box(b, turns, w, h) for b in ball]
            h, w = img.shape[:2]
            cv2.imwrite(os.path.join(img_dir, name), img, [cv2.IMWRITE_JPEG_QUALITY, 95])
            turned += 1
        else:
            shutil.copyfile(path, os.path.join(img_dir, name))
        img_id += 1
        coco["images"].append({"id": img_id, "file_name": name, "width": w, "height": h})
        for cat, boxes in ((PLAYER, people), (BALL, ball)):
            for l, t, r, b in boxes:
                ann_id += 1
                coco["annotations"].append({
                    "id": ann_id, "image_id": img_id, "category_id": cat,
                    "bbox": [l, t, r - l, b - t], "area": (r - l) * (b - t), "iscrowd": 0})
        added, players, balls = added + 1, players + len(people), balls + len(ball)
        if n % 200 == 0:
            print(f"{n}/{len(files)}", flush=True)

    with open(ann_path, "w") as f:
        json.dump(coco, f)
    with open(os.path.join(a.out, "ATTRIBUTION.txt"), "a") as f:
        f.write(f"{ATTRIBUTION} ({a.source_split} split used as {a.split}; player boxes added by {a.model}, not by the authors)\n")
    print(f"added {added} images ({turned} turned upright), {players} machine-made player boxes, {balls} ball boxes to {ann_path}")


if __name__ == "__main__":
    main()
