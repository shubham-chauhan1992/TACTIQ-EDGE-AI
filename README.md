# TactiQ Edge AI

Offline, on-device AI football coaching assistant for iPhone (target: iPhone 16 Pro).
All recording, inference and analysis run on the phone; no network access is used.

## Status: Milestone 1 (in progress)

| Area | State |
|---|---|
| Engine package `TactiQCore` | Builds; 29 unit tests pass on Linux |
| SQLite schema v1 (21 tables), export, delete-all | Done, tested |
| Camera, landscape HEVC recording, interruption recovery | Written; needs Xcode/CI compile and on-device test |
| Core ML detector pipeline + benchmark | Written; **no trained model yet, so detection shows as unavailable** |
| Teams, players, coach ratings screens | Written |
| Tracking, calibration, tactics, reports | Later milestones |

## Layout
* `Sources/TactiQCore` – platform-independent engine (geometry, YOLOX decoding, NMS, performance policies, SQLite store)
* `Tests/TactiQCoreTests` – unit tests
* `App/` – SwiftUI iOS app (camera, Core ML, screens); `project.yml` generates the Xcode project
* `AppTests/` – simulator integration tests (recording writer, preprocessing, no-model state)
* `ml/` – YOLOX to Core ML conversion
* `docs/` – build, device testing, model licences

See `docs/BUILD.md` to build.
