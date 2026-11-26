<!--
Title: use a Conventional Commit, e.g. "feat(sabnzbd): add queue priorities" or "fix(player): keep subtitle offset per title".
Never include API keys, tokens, hostnames, IP addresses or private library content in code, fixtures, logs or screenshots.
-->

## What and why

<!-- What does this change, and why? Link the issue and the roadmap ID(s). -->

Closes #
Roadmap: <!-- e.g. STACK-4, PLAY-S5 -->

## Screenshots / recordings

<!-- Required for UI changes: before and after, light and dark. Generated from fixtures, never a real library. -->

## Checklist

**Build and tests**
- [ ] The app builds (`xcodegen generate` then `xcodebuild … CODE_SIGNING_ALLOWED=NO build`)
- [ ] `PilothouseKit` still builds on Linux (no unguarded Apple-only API in `Sources/PilothouseKit`)
- [ ] Tests added or updated (unit, provider contract, container integration where relevant), and `swift test` passes
- [ ] Snapshots re-recorded for intended visual changes and committed in this PR

**Design and accessibility**
- [ ] Only `PilothouseUI` tokens in feature code (no ad-hoc paddings, radii, fonts or colours)
- [ ] Every new action has a visible control, a context-menu item and a menu command
- [ ] Accessibility: VoiceOver labels, keyboard operation and focus order, contrast (incl. Increase Contrast)
- [ ] Reduce Motion alternative for any new animation; Reduce Transparency fallback for any new glass
- [ ] Checked at small (900 × 600) and large window sizes: no overlap, bad clipping or awkward gaps

**Localization and docs**
- [ ] New user-facing strings are in the String Catalog with English and French
- [ ] `docs/compatibility.md` updated if provider support or tested versions changed
- [ ] Docs / ADR updated if behaviour or architecture changed

**Privacy**
- [ ] No personal data, keys, hostnames or IPs in code, fixtures, logs or screenshots
