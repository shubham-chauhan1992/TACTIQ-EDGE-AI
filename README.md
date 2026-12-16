# TactiQ Edge AI

Offline, on-device AI football coaching assistant for iPhone (target: iPhone 16 Pro).
All recording, inference and analysis run on the phone; no network access is used.

## Status: R1 (season start) in progress

| Area | State |
|---|---|
| `TactiQCore` engine | 64 unit tests pass (Linux Docker and macOS CI) |
| Camera, landscape HEVC recording, interruption recovery | Compiles in CI; needs on-device testing |
| Core ML detector pipeline + benchmark | Compiles; **no trained model yet, so detection shows as unavailable** |
| Tracking (ByteTrack + Kalman), ball tracker, kit-colour teams, coach corrections | Done in core + app |
| Pitch calibration, live tactical pitch, camera-move warning | Done in core + app |
| Formation builder, lineup, intended vs observed formation, heatmaps, post-match report | Done in core + app |
| Live recommendations, half-time report, second-device view | Later milestones (see Technical Documentation) |

## Layout
* `Sources/TactiQCore` – platform-independent engine (geometry, YOLOX decoding, NMS, performance policies, SQLite store)
* `Tests/TactiQCoreTests` – unit tests
* `App/` – SwiftUI iOS app (camera, Core ML, screens); `project.yml` generates the Xcode project
* `AppTests/` – simulator integration tests (recording writer, preprocessing, no-model state)
* `ml/` – YOLOX to Core ML conversion
* `docs/` – build, device testing, model licences

See `docs/BUILD.md` to build.
