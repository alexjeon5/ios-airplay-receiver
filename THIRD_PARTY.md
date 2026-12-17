# Third-party components

AirMirror as a whole is distributed under the GNU General Public License v3 (`LICENSE`),
because it links UxPlay, which is GPLv3.

| Component | Where | License |
|---|---|---|
| [FDH2/UxPlay](https://github.com/FDH2/UxPlay) `lib/` (only `lib/` is built; `renderers/` and `uxplay.cpp` are not) | `external/UxPlay` (submodule) | GPLv3 (project); individual `lib/` files from shairplay/RPiPlay are LGPL-2.1+ (see file headers) |
| llhttp (bundled in UxPlay `lib/llhttp`) | `external/UxPlay/lib/llhttp` | MIT (`lib/llhttp/LICENSE-MIT`) |
| playfair (bundled in UxPlay `lib/playfair`) | `external/UxPlay/lib/playfair` | see `lib/playfair/LICENSE.md` |
| [libplist](https://github.com/libimobiledevice/libplist) 2.8.1 | `external/libplist` (submodule) | LGPL-2.1+ (`COPYING.LESSER`) |
| [OpenSSL](https://github.com/openssl/openssl) 3.5.10 (libcrypto only) | `external/openssl` (submodule) | Apache-2.0 |

Architecture references (no code copied verbatim unless noted in the file):
- [jqssun/android-airplay-server](https://github.com/jqssun/android-airplay-server) (GPLv3): structure of building only UxPlay `lib/` and implementing `raop_callbacks_t`; ALAC / AAC-ELD decoder configuration.
- [neon443/AirAP](https://github.com/neon443/AirAP): Bonjour Info.plist keys.
