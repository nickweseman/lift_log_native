# Issue #20 — Cherry-pick boxed equipment label style from `lift_log` (`64468cf`)

Date: 2026-12-31
Branch: `mc/issue-20` (PR #26)

## What changed

- Cherry-picked only the boxed `.machine` equipment label CSS rule from `lift_log#5` (`64468cf473a463650e00dc3535fd2e68af87c419`) into `web/upstream/css/app.css` (blob `b8663d3f254c9cb30d87951a2ef7892145ef1440`), giving `.machine` its own border (`1px solid #454b5e`), fill (`#2e3445`), padding (`1px 7px`), radius (`6px`), and bold weight (`700`) so equipment labels never read as set text.
- Added regression test coverage in `tests/native-ui.test.mjs` (`equipment label renders with boxed style (cherry-picked from lift_log#5 / 64468cf) without withdrawn emoji changes`).

## Decisions

- Per owner's revised scope (`#20` comment `8259298962`, 2026-12-31), excluded the withdrawn sample emoji commits (`lift_log#7` 💪 picker heading and `lift_log#9` 🏋️ Today title).
- Kept `web/UPSTREAM_COMMIT` pinned at `67c806f48d64ad495285ec2a32b1084f574532e0` so it does not falsely imply the withdrawn emoji commits were pulled.
- Left `web/upstream/{index.html,js/main.js,js/ui-today.js,sw.js}`, `web/native/*`, `Core/*`, `ios/*`, and `AGENTS.md` untouched.

## Verification

- Local `npm test`: passes all Node tests including the new `.machine` / withdrawn-emoji regression test (exact count recorded in PR #26 verification output).
- Local `npm run web:build`: produces `build/public/css/app.css` with the boxed `.machine` rule, `build/public/index.html` with `<h1 id="title">Today’s workout</h1>`, and no `build/public/sw.js`.
- CI: `Tests`, `IPA Build`, and `IPA Inspection` run on PR #26 and again on `master` after merge.

## Open / unverified

- Real-device visual confirmation of the boxed `.machine` equipment label on iPhone after reinstalling the merged `master` `LiftLog.ipa` via WatchBridge.
