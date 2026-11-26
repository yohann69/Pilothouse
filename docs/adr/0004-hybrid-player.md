# 4. Hybrid player: AVPlayer first, libmpv for lossless playback

Date: 2026-11-26

## Status

Proposed

## Context

Library mode must play everything a media server holds, from MP4 HEVC to MKV 4K HDR / Dolby Vision with TrueHD or DTS-HD audio and PGS or ASS subtitles, at the best possible quality with the least server work (ROADMAP §5.1).

- **AVPlayer** is native, efficient and integrates with Picture in Picture, AirPlay, Now Playing and EDR, but only plays MP4/MOV/M4V with a limited set of codecs, cannot render image-based subtitles (PGS, VobSub) or styled ASS, and cannot decode TrueHD or DTS.
- **Server transcoding** plays anything but costs server CPU and loses quality.
- **libmpv** (through MPVKit) decodes and renders almost everything, including lossless TrueHD/DTS-HD to multichannel PCM, exact PGS/ASS and Dolby Vision profile 7, but is a large LGPL dependency whose HDR/EDR behaviour on macOS must be proven. VLCKit and KSPlayer were considered as alternatives (ROADMAP §16).

macOS cannot bitstream TrueHD or DTS-HD to a receiver, so "lossless" means decoding to PCM on the Mac.

## Decision

Build a hybrid player with three paths, chosen per playback by a decision engine:

- **A. Native direct play** with AVPlayer when the container, codecs and chosen subtitle are supported.
- **B. Direct stream (remux)**: the media server remuxes to HLS without re-encoding video and converts only incompatible audio; played by AVPlayer.
- **C. Lossless direct play** with **libmpv via MPVKit**, dynamically linked, when the file needs it or the user prefers "Maximum quality" (always for image-based subtitles).
- A full server transcode is a last resort, flagged in the UI.

The client profile sent to the server (Plex `X-Plex-Client-Profile-Extra`, Jellyfin/Emby `DeviceProfile`) declares the Mac's real capabilities so servers do not transcode needlessly. Users can force Automatic, Always native or Always maximum quality, globally, per library or per title.

This stays *Proposed* until a prototype validates path C: EDR output and tone mapping, 4K Dolby Vision performance, gpu-next on Vulkan via MoltenVK versus OpenGL, and embedding in an AppKit/SwiftUI window.

## Consequences

- Most content plays natively with no server load, and the hard cases still play losslessly.
- Two playback stacks must be maintained, tested (media matrix, ROADMAP §13.2) and given the same controls, track pickers and shortcuts.
- LGPL obligations: dynamic linking, license notices and documented binary sources for libmpv and its dependencies.
- Path C lands after the native player (M2 then M4), so some files fall back to remux or transcode until then.
- If the prototype fails on HDR or performance, path B is preferred for Dolby Vision and this ADR will be revised or superseded.
