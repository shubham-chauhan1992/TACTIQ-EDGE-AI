# On-device test checklist (Milestone 1)

Run on the iPhone 16 Pro in airplane mode. Record results in the test-case tracker.

1. First launch asks for camera and microphone; denying the microphone still allows silent recording.
2. Portrait: record button disabled with a "rotate to landscape" hint. Both landscape directions record upright video.
3. Record 5 minutes at 1080p30: file plays back in the Matches tab, size about 62 MB/min.
4. Full match: record 100 minutes on a tripod; note battery %, thermal state, dropped-frame count.
5. Interruption: receive a phone call / open Control Center camera mid-recording. A second segment starts afterwards; both segments play.
6. Force-quit while recording, relaunch: the recording is listed as Interrupted and plays up to the last 10 s fragment.
7. Without a model: dashboard and record screen say detection is unavailable; no boxes appear.
8. With an imported model: boxes appear; HUD shows detector FPS, latency and thermal state; run the benchmark in AI models and record the numbers for each compute unit.
9. Settings: export produces a JSON file; delete-all removes teams, players and videos.
