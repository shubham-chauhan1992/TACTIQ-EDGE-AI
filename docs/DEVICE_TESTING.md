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

# On-device checklist (M3 tracking and M4 analysis)

Needs an imported detector model.

10. Tracking IDs: during a match, IDs stay on the same player through normal running; note ID switches per 10 minutes.
11. Kit colours: after about 30 s of play the banner changes from "Learning kit colours" to Team A/B. Choose your team. Check most boxes have the right colour. If both kits are similar, the banner says so and tapping a player lets you set the team.
12. Tap a player: set team and link to a squad player. The label shows ✓ and the link survives in the report.
13. Ball: a filled yellow dot when detected; a hollow dashed dot labelled "predicted" for up to 1 s when hidden; nothing after that.
14. Calibration: tap 4+ landmarks; the fit error is shown. Walk to a known spot (e.g. penalty spot) and check the dot on the mini pitch lands within about 1–2 m.
15. Move the tripod slightly: within about 10 s the "camera seems to have moved" warning appears.
16. Match plan: pick a formation, drag a position, assign players and subs, save. Reopen: everything is kept.
17. Mark kick-off, half-time and second half with the clock button, then build the post-match report from the Matches tab: formation per half, width/depth/area, line gaps, heatmaps and linked players' sections appear, each value tagged observed or estimated.
