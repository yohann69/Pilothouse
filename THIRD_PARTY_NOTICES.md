# Third-party notices

Pilothouse itself is MIT-licensed. It ships with the components below; their licences apply to them.

## Lossless player (MPVKit)

The lossless playback engine uses [MPVKit](https://github.com/mpvkit/MPVKit) **1.0.0, LGPL build** (`MPVKit`
product, not `MPVKit-GPL`). Every library is embedded as a **separate dynamic framework** in
`Pilothouse.app/Contents/Frameworks`, so it can be replaced with a modified build, as the LGPL requires.
Sources: MPVKit's repository and each project's own repository below; the exact build scripts are in MPVKit
(`make build`).

| Component | Framework(s) | Licence |
| --- | --- | --- |
| MPVKit packaging | — | LGPL-3.0 |
| [mpv](https://github.com/mpv-player/mpv) | Libmpv | LGPL-2.1-or-later (LGPL build) |
| [FFmpeg](https://ffmpeg.org) | Libavcodec, Libavformat, Libavfilter, Libavutil, Libavdevice, Libswresample, Libswscale | LGPL-2.1-or-later (built without GPL parts) |
| [libplacebo](https://code.videolan.org/videolan/libplacebo) | Libplacebo | LGPL-2.1-or-later |
| [libass](https://github.com/libass/libass) | Libass | ISC |
| [dav1d](https://code.videolan.org/videolan/dav1d) | Libdav1d | BSD-2-Clause |
| [libbluray](https://code.videolan.org/videolan/libbluray) | Libbluray | LGPL-2.1-or-later |
| [libdovi](https://github.com/quietvoid/dovi_tool) | Libdovi | MIT |
| [FreeType](https://freetype.org) | Libfreetype | FreeType License (FTL) |
| [FriBidi](https://github.com/fribidi/fribidi) | Libfribidi | LGPL-2.1-or-later |
| [HarfBuzz](https://github.com/harfbuzz/harfbuzz) | Libharfbuzz | MIT ("Old MIT") |
| [LuaJIT](https://luajit.org) | Libluajit | MIT |
| [OpenSSL](https://www.openssl.org) | Libcrypto, Libssl | Apache-2.0 |
| [shaderc](https://github.com/google/shaderc) | Libshaderc_combined | Apache-2.0 |
| [uchardet](https://www.freedesktop.org/wiki/Software/uchardet/) | Libuchardet | MPL-1.1 / GPL-2.0 / LGPL-2.1 (tri-licence; used under LGPL/MPL) |
| [libunibreak](https://github.com/adah1972/libunibreak) | Libunibreak | zlib |
| [Little CMS](https://www.littlecms.com) | lcms2 | MIT |
| [GnuTLS](https://gnutls.org) | gnutls | LGPL-2.1-or-later |
| [Nettle](https://www.lysator.liu.se/~nisse/nettle/) | nettle, hogweed | LGPL-3.0-or-later / GPL-2.0-or-later (dual; used under LGPL) |
| [GMP](https://gmplib.org) | gmp | LGPL-3.0-or-later / GPL-2.0-or-later (dual; used under LGPL) |
| [uavs3d](https://github.com/uavs3/uavs3d) | Libuavs3d | see the upstream licence |
| [MoltenVK](https://github.com/KhronosGroup/MoltenVK) (via MPVKit) | — | Apache-2.0 |

## Other dependencies

| Component | Licence |
| --- | --- |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | MIT |

## Data sources

Ratings and metadata shown in the Library come from the services you connect and from public pages
(TMDB images via your request service, Wikidata, Letterboxd, AlloCiné). Their content belongs to their owners;
Pilothouse only displays it.

## Lyrics sources

Online lyrics come from [LRCLIB](https://lrclib.net) (open database, no account) and Kugou's public lyrics service, only when
"Find lyrics online" is on in Settings › Music. The KRC format and its decoding steps follow the documentation in
[Lyricify-Lyrics-Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper) (Apache License 2.0, © 2023 XY Wang, WXRIW); no code
from that project is included.
