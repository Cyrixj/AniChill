# AniChill

A native anime player for iPhone and iPad (iOS 17 and later). Browse the Kitsu catalogue, watch and download through source modules you add yourself.

AniChill hosts no video and ships with one source of its own: **Open Cinema**, a dozen animated films released under Creative Commons. Everything else is added by the person using the app, who is responsible for using sources they're allowed to use.

## Layout

| Folder | What it holds |
|---|---|
| `Sources/SourceEngine` | Repositories and signatures, module packages, permissions, network policy, JavaScript host |
| `Sources/MediaCore` | HLS inspection, stream order, recovery steps, subtitles, download queue rules |
| `Sources/LibraryCore` | Kitsu, AniSkip and Tenrai clients, title matching, SQLite library |
| `App` | SwiftUI interface, AVPlayer controller, download transfers |
| `Modules/open-cinema` | Source of the built-in module; `Tools/pack_module.sh open-cinema` packs it |
| `Fixtures/media` | Generated test streams, served by `Tools/fixture_server.py` |
| `Tests`, `AppTests`, `AppUITests` | Unit, simulator integration and whole-app tests |

The three libraries don't depend on UIKit, so a tvOS app can reuse them.

## Building

```sh
brew install xcodegen
swift test                     # library tests, on a Mac
xcodegen generate
open AniChill.xcodeproj
```

Every push builds an unsigned arm64 IPA in GitHub Actions (artifact `AniChill-unsigned`). Sign it before installing. For the simulator tests, first run `python3 Tools/fixture_server.py 8123`.

## Module support

AniChill runs video modules written for the [Synthetiq module contract](https://synthetiq.uk/modules/), versions 2 to 4: `searchResults`, `extractDetails`, `extractEpisodes`, `extractStreamUrl`, `discoveryHome`, `discoveryFeed` and `liveHome`, with `fetchv2` and `fetch` for requests.

- **Integrity.** Signed repositories are verified against their publisher key, which is remembered from the first import. Every package must match its listed SHA-256 checksum.
- **Permissions.** Quick Review shows what a module asks for once. The approval is tied to that exact package. A signed update that asks for nothing new keeps it; anything more is shown as a change.
- **Isolation.** Each module has its own JavaScript context and cookies. It reaches public `https` addresses only: never the home network, files or other modules.
- **Not supported.** Manga, novel and music modules, DRM, and getting past a site's bot checks or sign-in walls.

See `docs/STATUS.md` for what has been verified and how.
