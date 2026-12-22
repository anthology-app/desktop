# Third-party dependencies

Anthology uses [GPL-3.0-only](../LICENSE). Dependencies retain their upstream licenses and notices. See [development](development.md) for required versions and [asset attribution](ATTRIBUTION.md) for artwork credits.

## Desktop and playback

Arch uses system libraries. The [Flatpak](flatpak.md) builds libmpv, libplacebo, libass, libXpresent and libqrencode alongside the GNOME runtime.

| Component | Role | License |
| --- | --- | --- |
| GLib, GTK 4, libadwaita, JSON-GLib, libsecret | Desktop UI, data handling and keyring access | LGPL-2.1-or-later |
| libsoup 3 | HTTP requests | LGPL-2.0-or-later |
| GnuTLS library | Encrypted sync | LGPL-2.1-or-later |
| libqrencode | Pairing codes | LGPL-2.1-or-later |
| [SQLite](https://sqlite.org/copyright.html) | Local library | Public domain |
| [mpv](https://github.com/mpv-player/mpv/blob/master/Copyright) | Media playback | GPL-2.0-or-later or LGPL-2.1-or-later depending on the build |
| [FFmpeg](https://www.ffmpeg.org/legal.html) | Media processing | LGPL or GPL depending on build options |
| libXpresent | X11 presentation support for Flatpak libmpv | X11-style permissive license, see the bundled COPYING file |
| libepoxy | OpenGL support | MIT |
| libplacebo | Video rendering | LGPL-2.1-or-later |
| libass | Subtitle rendering | ISC |

## Browsing, extraction and downloads

Both packages include the locked JavaScript modules and Python wheels. Arch uses system Python, Deno and Mutagen. Flatpak uses runtime Python and bundles Deno, Mutagen and the reviewed yt-dlp nightly.

| Component | License or upstream notices |
| --- | --- |
| Deno and YouTube.js | MIT |
| @bufbuild/protobuf | Apache-2.0 and BSD-3-Clause |
| fflate | MIT |
| meriyah | ISC |
| Python | PSF-2.0 |
| ytmusicapi, charset-normalizer, urllib3 | MIT |
| requests | Apache-2.0 |
| certifi | MPL-2.0 |
| idna | BSD-3-Clause |
| Mutagen | GPL-2.0-or-later |
| [yt-dlp nightly and bundled components](https://github.com/yt-dlp/yt-dlp#license) | Unlicense for yt-dlp source, with separate notices for bundled code |
| [GnuPG](https://www.gnupg.org/license.html) | GPL and LGPL family licenses by component |

The [Arch package](packaging.md) uses GnuPG to verify the signed checksum list for extractor updates. The [reviewed manifest](../helpers/music/yt-dlp-nightly.json) records the pinned nightly.
