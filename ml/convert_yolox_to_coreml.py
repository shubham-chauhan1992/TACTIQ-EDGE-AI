#!/usr/bin/env python3
"""Convert a trained YOLOX checkpoint into a Core ML .mlpackage that the
TactiQ app can import.

The exported model:
  * takes one BGR image input (no normalisation, like YOLOX legacy=False),
    letterboxed top-left with grey 114 padding by the app;
  * outputs one tensor [1, anchors, 5 + classes] with boxes already decoded to
    input pixels (decode_in_inference=True), objectness and class scores
    sigmoid-activated. NMS runs in the app (TactiQCore.YOLOXDecoder);
  * stores its class names and format in user-defined metadata
    (tactiq.classes etc.), which the app requires to load it.

Example:
  python ml/convert_yolox_to_coreml.py \
      --exp yolox_tiny_football.py --ckpt work/best_ckpt.pth \
      --classes player goalkeeper referee ball \
      --version 2026.01.0 --training-data "SoccerNet-Tracking (research licence)" \
      --precision float16 --out TactiQDetector.mlpackage

Precision: float16 is the default (Neural Engine native). --precision int8
applies weight-only linear quantisation; check mAP with ml/evaluate.py
before shipping an int8 model.
"""
import argparse
import json
import sys


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--exp", required=True, help="YOLOX experiment file (e.g. yolox_tiny_football.py)")
    p.add_argument("--ckpt", required=True, help="trained checkpoint .pth")
    p.add_argument("--classes", nargs="+", required=True, help="class names in training order")
    p.add_argument("--input-size", type=int, nargs=2, default=[640, 640], metavar=("H", "W"))
    p.add_argument("--version", required=True, help="model version string shown in the app")
    p.add_argument("--architecture", default="YOLOX-Tiny")
    p.add_argument("--license", default="Apache-2.0 (YOLOX code); weights: see training data licence")
    p.add_argument("--training-data", required=True, help="datasets used, with their licences")
    p.add_argument("--precision", choices=["float16", "float32", "int8"], default="float16")
    p.add_argument("--out", default="TactiQDetector.mlpackage")
    return p.parse_args()


def main():
    args = parse_args()
    import coremltools as ct
    import torch
    from yolox.exp import get_exp

    exp = get_exp(args.exp, None)
    if exp.num_classes != len(args.classes):
        sys.exit(f"--classes has {len(args.classes)} names but the experiment has num_classes={exp.num_classes}")
    model = exp.get_model()
    ckpt = torch.load(args.ckpt, map_location="cpu")
    model.load_state_dict(ckpt.get("model", ckpt))
    model.eval()
    model.head.decode_in_inference = True

    h, w = args.input_size
    example = torch.rand(1, 3, h, w) * 255.0
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
        out = traced(example)
    expected_anchors = sum((h // s) * (w // s) for s in (8, 16, 32))
    assert out.shape == (1, expected_anchors, 5 + len(args.classes)), f"unexpected output shape {tuple(out.shape)}"

    mlmodel = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, h, w), color_layout=ct.colorlayout.BGR, scale=1.0)],
        outputs=[ct.TensorType(name="detections")],
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT32 if args.precision == "float32" else ct.precision.FLOAT16,
        convert_to="mlprogram",
    )
    if args.precision == "int8":
        from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
        cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric"))
        mlmodel = linear_quantize_weights(mlmodel, config=cfg)

    mlmodel.short_description = "TactiQ football detector (players, goalkeepers, referees, ball)"
    mlmodel.version = args.version
    mlmodel.license = args.license
    meta = mlmodel.user_defined_metadata
    meta["tactiq.classes"] = json.dumps(args.classes)
    meta["tactiq.box_format"] = "decoded"
    meta["tactiq.layout"] = "anchors_first"
    meta["tactiq.letterbox"] = "top_left"
    meta["tactiq.pad_value"] = "114"
    meta["tactiq.architecture"] = args.architecture
    meta["tactiq.version"] = args.version
    meta["tactiq.license"] = args.license
    meta["tactiq.training_data"] = args.training_data
    meta["tactiq.precision"] = args.precision
    mlmodel.save(args.out)
    print(f"Saved {args.out}: input {w}x{h}, {expected_anchors} anchors, classes {args.classes}")


if __name__ == "__main__":
    main()
