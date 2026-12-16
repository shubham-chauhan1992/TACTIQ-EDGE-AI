#!/usr/bin/env python3
"""Add a COCO export of our own labelled footage (Label Studio, run locally) into the training set.

Category names in the export are matched by name to player, goalkeeper, referee, ball;
anything else is dropped. Images are copied into <out>/<split>2017 with a prefix so names
never clash with SoccerTrack tiles.

Example:
    python ml/merge_coco.py --images ls_export --ann ls_export/result.json \
        --out datasets/football --split train --prefix own_match1
"""
import argparse
import json
import os
import shutil

NAMES = ("player", "goalkeeper", "referee", "ball")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--images", required=True)
    p.add_argument("--ann", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--split", choices=["train", "val"], default="train")
    p.add_argument("--prefix", required=True)
    a = p.parse_args()

    with open(a.ann) as f:
        src = json.load(f)
    name_to_new = {c["id"]: NAMES.index(c["name"].strip().lower()) for c in src["categories"]
                   if c["name"].strip().lower() in NAMES}
    img_dir = os.path.join(a.out, f"{a.split}2017")
    ann_path = os.path.join(a.out, "annotations", f"instances_{a.split}2017.json")
    os.makedirs(img_dir, exist_ok=True)
    os.makedirs(os.path.dirname(ann_path), exist_ok=True)
    dst = {"images": [], "annotations": [], "categories": [{"id": i, "name": n} for i, n in enumerate(NAMES)]}
    if os.path.exists(ann_path):
        with open(ann_path) as f:
            dst = json.load(f)
    next_img = max([i["id"] for i in dst["images"]], default=0)
    next_ann = max([x["id"] for x in dst["annotations"]], default=0)
    remap = {}
    for im in src["images"]:
        next_img += 1
        remap[im["id"]] = next_img
        new_name = f"{a.prefix}_{os.path.basename(im['file_name'])}"
        shutil.copy(os.path.join(a.images, im["file_name"]), os.path.join(img_dir, new_name))
        dst["images"].append({"id": next_img, "file_name": new_name, "width": im["width"], "height": im["height"]})
    kept = 0
    for an in src["annotations"]:
        if an["category_id"] not in name_to_new or an["image_id"] not in remap:
            continue
        next_ann += 1
        kept += 1
        x, y, w, h = an["bbox"]
        dst["annotations"].append({"id": next_ann, "image_id": remap[an["image_id"]],
                                   "category_id": name_to_new[an["category_id"]],
                                   "bbox": [x, y, w, h], "area": w * h, "iscrowd": 0})
    with open(ann_path, "w") as f:
        json.dump(dst, f)
    print(f"added {len(remap)} images and {kept} boxes to {ann_path}")


if __name__ == "__main__":
    main()
