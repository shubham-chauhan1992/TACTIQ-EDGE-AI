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

# On-device checklist (R1 additions, 19 Dec)

18. Live suggestions: with calibration, kit colour chosen and kick-off marked, nothing appears for the first 5 minutes. After that, cards appear at most every 3 minutes; Dismiss keeps the same card away for 10 minutes; the status line says why suggestions are paused (under 70% tracked, camera moved, no pitch, no GoPro feed). Check each card's numbers against what you saw on the pitch.
19. Settings › Live suggestions: switch a type off and change sensitivity; the change applies straight away. Cards and your Accept/Dismiss answers appear in the post-match report.
20. 5-a-side: create a 5-a-side team, pick each preset (2-2, 1-2-1, 2-1-1, 1-1-2, 3-1), calibrate with the real pitch size (default 40 x 20 m). The report reads the shape as two lines. Updating from an earlier TestFlight build keeps existing teams and matches.
21. Pitch check: point the camera away from the pitch for about 5 s: "No pitch in view" appears, boxes still show, the mini pitch stops updating, recording carries on. "Use anyway" hides it for the rest of the match.
22. Second iPhone: on the recording iPhone switch on Settings › Second iPhone viewer › Share live view, tap Pair a viewer. On the second iPhone (same app) tap Use this iPhone as a viewer, pick the recording iPhone, enter the PIN. Check the summary updates about twice a second, cards arrive, Accept/Dismiss on the viewer closes the card on the recording iPhone, Revoke disconnects it, and no video appears. Try at 10, 30 and 50 m.
23. GoPro HERO13: set the lens to Linear and turn on pairing on the GoPro. Record › GoPro (Beta) › Find GoPro, connect, accept the pairing prompt, join the GoPro's Wi-Fi in iPhone Settings with the shown password, come back. The feed and its estimated delay appear; calibrate from the GoPro image; Start analysis (optionally starts GoPro recording). Switch the GoPro off for 10 s: "No feed" shows, suggestions pause, and the feed comes back by itself when the GoPro is on again. Note FPS, delay and phone temperature over 20 minutes.
