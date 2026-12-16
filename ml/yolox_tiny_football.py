#!/usr/bin/env python3
"""YOLOX-Tiny experiment for the TactiQ football detector.

Classes, in training order (must match --classes in convert_yolox_to_coreml.py):
    0 player, 1 goalkeeper, 2 referee, 3 ball

Data layout expected (made by prepare_soccertrack.py and merge_coco.py):
    datasets/football/
        train2017/*.jpg      val2017/*.jpg
        annotations/instances_train2017.json
        annotations/instances_val2017.json

Train (from the YOLOX source folder):
    python tools/train.py -f <repo>/ml/yolox_tiny_football.py -d 1 -b 8 --fp16 -c yolox_tiny.pth
On a 4 GB GPU (GTX 1650) use -b 8, or -b 4 if you run out of memory. If the loss turns
into nan, drop --fp16 (GTX 16-series cards can be unstable in half precision).
"""
import os

from yolox.exp import Exp as BaseExp

CLASSES = ("player", "goalkeeper", "referee", "ball")


class Exp(BaseExp):
    def __init__(self):
        super().__init__()
        # YOLOX-Tiny backbone
        self.depth = 0.33
        self.width = 0.375
        self.act = "silu"
        self.num_classes = len(CLASSES)

        # 640 input: the ball is only a few pixels wide in a full-pitch shot, so keep resolution.
        self.input_size = (640, 640)
        self.test_size = (640, 640)
        self.multiscale_range = 3
        self.random_size = None

        # Augmentation tuned for a fixed wide camera: no flips upside down, mild scale jitter.
        self.mosaic_prob = 1.0
        self.mixup_prob = 0.0
        self.enable_mixup = False
        self.mosaic_scale = (0.5, 1.5)
        self.degrees = 0.0
        self.shear = 0.0
        self.flip_prob = 0.5
        self.hsv_prob = 1.0

        # Fine-tuning schedule (from COCO yolox_tiny.pth)
        self.max_epoch = 60
        self.no_aug_epochs = 10
        self.warmup_epochs = 3
        self.basic_lr_per_img = 0.01 / 64.0
        self.eval_interval = 5
        self.print_interval = 20
        self.data_num_workers = 2  # Windows/WSL friendly

        self.data_dir = os.environ.get("TACTIQ_DATA", "datasets/football")
        self.train_ann = "instances_train2017.json"
        self.val_ann = "instances_val2017.json"
        self.exp_name = "yolox_tiny_football"
