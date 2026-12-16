# Models and licences

| Component | Licence | Status | Notes |
|---|---|---|---|
| YOLOX (code, COCO weights) | Apache-2.0 | Chosen base detector | Commercial/App Store use allowed; keep the NOTICE. |
| RTMDet (MMDetection) | Apache-2.0 | Alternative | Heavier toolchain (MMCV); conversion path not written yet. |
| Ultralytics YOLOv5/v8/11 | **AGPL-3.0** | Not used | Shipping in a closed-source app needs an Ultralytics enterprise licence. |
| ByteTrack | MIT | Planned (Milestone 3) | Will be re-implemented in Swift. |
| SoccerTrack v2 data | CC BY 4.0 | Chosen for player boxes | Commercial use allowed with attribution: "SoccerTrack v2, Atom Scott et al., CC BY 4.0". |
| Own match footage | Owned; player/parent consent required | Planned | Source of ball, goalkeeper and referee labels and of the test set. |
| SoccerNet data | Gated; terms not yet reviewed | Not used | Not used in a shipped model until terms allow commercial use. |
| Apple Core ML / Vision | Apple SDK | In use | On-device only. |

Fine-tuned weights inherit the licence terms of their training data; record the dataset in the
`--training-data` argument so it is stored inside the model and shown in the app.
