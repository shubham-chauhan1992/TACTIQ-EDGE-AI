# Detector training and conversion

Status (2026-12-16): **no trained TactiQ detector exists yet.** The app shows detection as
unavailable until a model produced here is imported. Fine-tuning plan and dataset choice are
being written up in the technical documentation; this folder holds the conversion path the app
depends on.

1. `pip install -r requirements.txt` and YOLOX from source (Apache-2.0).
2. Fine-tune YOLOX-Tiny from its COCO checkpoint on football footage with classes
   `player, goalkeeper, referee, ball` (dataset licences must allow it; see docs/MODELS.md).
3. Convert: `python convert_yolox_to_coreml.py --exp ... --ckpt ... --classes player goalkeeper referee ball --version ... --training-data ...`
4. AirDrop or Files-copy the `.mlpackage` to the iPhone and import it in **Settings > AI models**.
   The app compiles it on-device, validates the metadata and runs the benchmark there.

For a pipeline smoke test you can convert the stock COCO YOLOX-Tiny weights with
`--classes` set to the 80 COCO names: the app then labels detections as generic `person` /
`ball` and warns that the model is not football-specific.
