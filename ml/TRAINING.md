# Detector training runbook

Goal for R1: a YOLOX-Tiny model that finds players (and, as well as our data allows,
goalkeepers, referees and the ball) in a wide shot from a tripod at halfway.
Classes and order: `player goalkeeper referee ball`.

## Step 1: public data for players (SoccerTrack v2, CC BY 4.0)
```bash
pip install huggingface_hub && hf auth login      # accept the dataset terms on huggingface.co first
for id in 118575 118576 118577 117093; do
  hf download --repo-type dataset --revision v1.2 --local-dir ~/data/SoccerTrack-v2 atomscott/soccertrack-v2 \
     --include "mot/$id.txt" --include "mot/clips/$id.mp4"
done
# each match has a 4-minute clip with boxes (mot/<id>.txt + mot/clips/<id>.mp4, ~300 MB each).
# Dataset split: train 118575 118576 118577 ..., val 117093. Accept the dataset terms on Hugging Face first.
python ~/tactiq/ml/prepare_soccertrack.py --root ~/data/SoccerTrack-v2 --matches <train ids> \
    --out ~/data/football --split train --every 25
python ~/tactiq/ml/prepare_soccertrack.py --root ~/data/SoccerTrack-v2 --matches <val id> \
    --out ~/data/football --split val --every 50
```
(The repo's download.sh --match fetches full videos and game-state files, not the clips.) Download only the clips and box files, not the full-length videos (the whole dataset is ~145 GB). Attribution goes to ATTRIBUTION.txt
and must also go in docs/MODELS.md and the app's credits.

## Step 1b: TeamTrack soccer (MIT, includes ball boxes)
Download the `teamtrack/soccer_side` folder (252 files with soccer_top) from the Kaggle dataset
atomscott/teamtrack (Kaggle API, no login needed). Use `teamtrack/`, not `teamtrack-mot/` (missing videos).
```bash
python ~/tactiq/ml/prepare_teamtrack.py --root ~/data/TeamTrack/soccer_side \
    --exclude F_20220220_1_1950_1980 --out ~/data/football --split train --every 25
python ~/tactiq/ml/prepare_teamtrack.py --root ~/data/TeamTrack/soccer_side \
    --sequences F_20220220_1_1950_1980 --out ~/data/football --split val --every 50
```

## Step 2: our own footage (needed for ball, goalkeeper, referee)
1. Film a practice match: tripod at halfway, raised as high as possible, whole pitch in frame, 1080p.
   Get consent from players (parents for under-18s) before filming.
2. Extract frames: `ffmpeg -i match.mov -vf fps=1 frames/%05d.jpg` (about 2,400 for 40 minutes; label 300-500).
3. Label locally with Label Studio (Apache-2.0, runs on your PC, footage never uploaded):
   `pip install label-studio && label-studio start`; project type "Object Detection with Bounding Boxes";
   labels exactly `player`, `goalkeeper`, `referee`, `ball`. Box the ball only when you can see it.
4. Export as COCO and merge. Keep a different half or match for validation:
```bash
python ~/tactiq/ml/merge_coco.py --images ls_export --ann ls_export/result.json \
    --out ~/data/football --split train --prefix own_match1
```

## Step 3: train
```bash
source ~/tactiq-ml/bin/activate && cd ~/YOLOX
TACTIQ_DATA=~/data/football python tools/train.py -f ~/tactiq/ml/yolox_tiny_football.py \
    -d 1 -b 8 -c yolox_tiny.pth -expn stage1_full
# no --fp16 on a GTX 1650: it produces invalid values after ~20 iterations. fp32 -b 8 peaks at ~3.6 GB.
# ~0.6 s/iteration, ~800 iterations per epoch -> 8-14 hours for 60 epochs. Keep the PC plugged in, sleep = Never.
# best weights: YOLOX_outputs/stage1_full/best_ckpt.pth
TACTIQ_DATA=~/data/football python tools/eval.py -f ~/tactiq/ml/yolox_tiny_football.py \
    -c YOLOX_outputs/stage1_full/best_ckpt.pth -b 8 -d 1 --conf 0.001
```
Record the per-class AP from eval.py in the test case tracker (TC-ML-001).

## Step 4: convert to Core ML and install
```bash
python ~/tactiq/ml/convert_yolox_to_coreml.py --exp ~/tactiq/ml/yolox_tiny_football.py \
    --ckpt YOLOX_outputs/stage1_full/best_ckpt.pth \
    --classes player goalkeeper referee ball --version 2027.01.0 \
    --training-data "SoccerTrack v2 (CC BY 4.0); TeamTrack (MIT); TactiQ own footage" --out TactiQDetector.mlpackage
```
Zip the .mlpackage, copy it to the iPhone (Files or OneDrive), and import it in Settings > AI models.
