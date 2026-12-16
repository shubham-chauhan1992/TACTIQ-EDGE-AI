# Training the detector on Windows (GTX 1650)

Training runs on your PC inside WSL2 (Linux on Windows). WSL2 is used because YOLOX and
coremltools install cleanly on Linux, and the NVIDIA driver shares the GPU with it.
Allow about 1 hour for setup. Nothing here touches the iPhone app.

## 1. Driver and WSL2 (once)
1. Update the NVIDIA driver from nvidia.com (Game Ready or Studio, any recent version).
   Do not install a CUDA driver inside Linux; the Windows driver covers it.
2. Open PowerShell as administrator and run `wsl --install -d Ubuntu-22.04`, then restart.
3. Open "Ubuntu" from the Start menu, create a user, then check the GPU: `nvidia-smi`
   It should list the GeForce GTX 1650 with 4096 MiB.

## 2. Python environment (in Ubuntu)
```bash
sudo apt update && sudo apt install -y python3-venv python3-dev git build-essential ffmpeg
python3 -m venv ~/tactiq-ml && source ~/tactiq-ml/bin/activate
pip install --upgrade pip
pip install "torch>=2.2,<2.6" torchvision --index-url https://download.pytorch.org/whl/cu121
python -c "import torch; print(torch.cuda.is_available(), torch.cuda.get_device_name(0))"   # True GeForce GTX 1650
git clone https://github.com/shubham-chauhan1992/TACTIQ-EDGE-AI.git ~/tactiq
pip install -r ~/tactiq/ml/requirements.txt
git clone https://github.com/Megvii-BaseDetection/YOLOX.git ~/YOLOX
cd ~/YOLOX && pip install -v -e . --no-build-isolation
wget https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.pth
```

## 3. Data
See TRAINING.md. Keep datasets under `~/data` inside Ubuntu (not under /mnt/c): it is much faster.

## Memory limits on a 4 GB card
- Start with `-b 8 --fp16`. If you see "CUDA out of memory", use `-b 4`.
- If the loss shows `nan`, remove `--fp16` (GTX 16-series cards can be unstable in half precision).
- Close games and browsers with hardware acceleration while training.
- Expect a few hours for a 60-epoch run on a few thousand images. If that is too slow, the same
  commands work unchanged on Google Colab.
