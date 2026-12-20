# AniChill 0.12.0 — integrated source discovery, dynamic request scopes and downloads

An original native media player for iPhone and iPad. Target: iOS 17+, anime,
movies and TV series, cinematic glass interface, user-supplied module repositories,
offline media and AniList integration.

## Implemented in source
- SwiftUI four-tab interface, adaptive iPhone/iPad layout.
- HTTPS manifest importer for documented repository schema 1 and basic legacy catalogs;
  displays module metadata for video sources and persists metadata locally.
- Module manifest contract v3 validation and handler identifiers.
- AVPlayer playback for direct media URLs and imported local MP4/MOV/M4V.
- Offline direct-file downloads for authorized MP4/MOV/M4V; no HLS download yet.
- Core XCTest cases and unsigned iOS build workflow.

## Not yet implemented / verified
- Module ZIP download, trusted publisher key pinning, signature verification, extraction
  and isolated JavaScript execution. Catalogue metadata is untrusted and no downloaded
  code is executed. Existing repository compatibility is **metadata only, unverified live**.
- Source search, episode resolution, discovery, cross-provider matching, playback history
  progress, MPV, AniList OAuth and synchronization, and advanced playback.
- Local Linux cannot compile iOS. The 0.1.0 macOS CI build passed; 0.2.0 must pass its own build, then a signed IPA needs physical iPhone/iPad testing.
- No proprietary binaries, provider code, icons, protected assets or credentials are included.

## Build on macOS
Install Xcode and XcodeGen, then:
```sh
swift test
xcodegen generate
open AniChill.xcodeproj
```
Select your signing team and device in Xcode. The GitHub Actions workflow also builds an
unsigned IPA; signing is required before installation.

## Development plan
1. Validate the live repository index against the decoder, pin approved publisher keys
   and verify signatures using the publisher's exact documented signing format.
2. Safely unpack authorized module ZIPs (size/entry limits; no traversal or symlinks),
   validate contracts and implement the sandboxed JavaScript host API with quotas,
   explicit network permissions and cancellation. Test against original legal fixtures.
3. Integrate media discovery, episode and playback resolution; test trusted modules and
   actual authorized playback end to end.
4. Integrate MPV with compatible libraries and licensing, AniList OAuth, downloads for
   supported content, playback history and extensive iPhone/iPad tests.

Repository format reference: https://synthetiq.uk/modules/

## 0.2.0 module-engine checkpoint
- Original JS demo implements all four video handlers and native Swift typed decoding.
  Demo UI searches, shows details and an episode, then plays an included six-second video.
  It uses no external media or network bridge. It is deliberately not a general-purpose
  repository module executor yet.
- CryptoKit SHA-256 and P-256 signature verification primitives and tamper tests.
  Neither publisher trust nor the exact external signature canonicalization is established.
- macOS CI now checks the publicly supplied live repository index against the Swift parser.
- 0.1.0 cloud build succeeded. 0.2.0 requires its own CI and physical device verification.


## 0.3.0 package manager
- ZIPFoundation 0.9.19 (MIT) reads JSON and JS in memory with path, count, size, CRC and identity checks; local ZIP import and catalogue download with SHA-256 checks.
- User explicitly reviews and saves inspected packages inactive. No external module code executes yet; a catalogue hash is not proof of publisher authenticity.
- Original async ZIP fixture exercises WebKit's promise-aware JavaScript bridge in a nonpersistent content process, using a pinned local digest. Remote loading is blocked and no fetch bridge is exposed. This is a preview, not a verified sandbox for third-party execution.
- Next: authorized external module runtime and scoped fetchv2, signature canonicalization/trust, source playback, MPV and AniList.

## 0.4.0 network module preview
- A pinned original ZIP module uses the documented fetchv2 calling convention for
  GET requests to AniChill's own public JSON catalogue. The native request broker
  allows only that exact URL, blocks redirects, credentials and arbitrary headers,
  and limits request count, concurrency, elapsed time and response size.
- Sources → Browse network test source → search → title details → episode resolves
  the original remote MP4 for AVPlayer and adds it to the media library.
- CI exercises the live catalogue through WebKit and compares downloaded video bytes
  to the bundled original. This is not general third-party source support: only the
  reviewed original fixture runs; POST, alternate hosts, redirects, playback headers,
  HLS offline downloads, MPV, and AniList synchronization remain outstanding.
- Requires signing and physical device playback testing.

## 0.5.0 signed installed module runtime
- Add the AniChill project's own GitHub URL as a repository, download the original network demo, and save it inactive. Open Review authorization, load the bundled test authorization, verify, inspect exact URLs and confirm consent. Search, details, episodes and direct MP4 playback use the installed ZIP.
- Third-party reviewed packages can use the same workflow with an independently trusted P-256 public key (base64 uncompressed X9.63) and AniChill v1 grant JSON. The envelope contains base64 payload bytes and base64 raw 64-byte ECDSA signature (r||s); the signature covers the exact decoded UTF-8 JSON bytes. See the sample grant and core decoder. Payload binds version 1, moduleId, moduleVersion, sha256, metadataURLs and mediaURLs.
- The bundled test publisher key is only for the fixture; the private key was not retained. No vendor signature verification is claimed. No automatic activation. Only exact raw.githubusercontent.com HTTPS file URLs, GET metadata, direct MP4, no custom headers/redirects for metadata. Consent is session-only. Native playback redirects are not yet independently verified. This is not a production sandbox or general Synthetiq runtime.
- CI checks wrong signer, modified payload, changed digest, URL denial, and installed package execution against the original public catalogue.

## 0.6.0 playback and library
- Redesigned home preview with original motion artwork, resume card and direct media.
- Playback session exposes status, retry, measured bitrate when available, speed control,
  native embedded audio and subtitle selection; saves resume progress for library media.
- Source episode controls honor sub/dub availability. Metadata GET bridge accepts a
  small set of standard Accept values; grant URL restrictions are unchanged.
- Original unencrypted HLS test stream with H.264/AAC and WebVTT subtitles in Fixtures/hls.
  Direct user-selected HTTPS HLS uses AVPlayer; CI compares live playlists, captions
  and MPEG-TS segments against the originals. Physical device playback is not CI-tested.
  Signed module HLS remains disabled until child request authorization is implemented.
- 0.5.0 physical iPhone tests reported successful by the user: launch, motion playback,
  network source playback and Synthetiq repository import. Vendor signatures,
  advanced source compatibility, AniList and HLS offline saving remain outstanding.

## 0.7.0 discovery and module management
- Video manifest decoder supports contract 2–4; v4 validates identity, release track
  and capability limits. Compatibility with all external modules is not established.
- Explicit discovery opt-in, bounded home sections, one-based feed calls and fresh
  episode resolution. Search remains the fallback on unsupported discovery.
- Documented alternating quality label/URL shape, validated and filtered through
  the package grant before offering choices in the source screen.
- Optional automatic repository checks on opening Sources; exact repository origin
  is recorded on new installs. Changed versions and republished digests are flagged,
  not silently installed. Previously saved packages without origin require re-review.
- Save/revoke authorization inputs bound to exact package digest; signature and consent
  still checked before each session. Replacing or removing the package clears approval.
- New signed v4 original discovery module in the public AniChill catalogue; two genuine
  video resolutions. Install it and load the matching test authorization to try it.
- No general vendor signature verification, arbitrary API hosts, module HLS, automatic
  playback failover or AniList sync yet. User confirmed 0.6.0 works on iPhone.


## 0.8.0 reviewed sources and module HLS

- Local review requires viewing the entry script and explicit session-only permission for exact URLs; publisher verification is not implied. Signed grants retain their original policy.
- Reviewed metadata requests allow explicit public HTTPS GET/HEAD with bounded responses, no redirects, cookies or credentials. Public DNS resolution is checked but not pinned; this is not a hardened sandbox.
- Module playback accepts approved raw GitHub MP4 and preflights a bounded immutable GitHub HLS VOD playlist graph (including subtitles). No DRM, live playlists, arbitrary media hosts or headers. AVPlayer performs its own media requests after preflight.
- Import or refresh the AniChill Original Sources repository and install AniChill HLS Demo. Open the installed source, review its code, load original test permissions, approve for the session, then open the source and select Motion preview.
- External vendor modules may use incompatible runtime APIs, response formats or dynamic URL scopes; compatibility beyond the original fixtures is not claimed.

## 0.9.0
- Combined search across up to 24 explicitly enabled installed modules, with per-source results and failures. Authorization is held in memory, not persisted; activate each source in its review screen and disable it in Sources or Search.
- Catalogue compatibility estimates and static entry hints distinguish metadata support, package inspection, and execution. Synthetiq publishes a signed binary catalogue; no vendor runtime or signature interoperability is claimed. The live repository schema remains checked in CI.
- Public HTTPS direct MP4/MOV/M4V media URLs without queries can be explicitly approved for reviewed modules; public DNS is checked before native playback, not pinned. Signed grant rules remain unchanged. Native AVPlayer resolves and fetches its media independently, including redirects.
- Immutable GitHub HLS VOD can now include explicit fMP4 initialization and segment references, in addition to MPEG-TS and subtitle playlists. No encryption, live, byte ranges, or arbitrary HLS hosts; fMP4 parser tested, device playback unverified.
- HLS bitrate cap and subtitle preference persist across play sessions. A bitrate cap is a preference, not a guaranteed resolution.

## 0.10.0
- AniList public anime title search and optional account connection via AniList's documented PIN redirect flow. Register a personal application in AniList developer settings with redirect URL `https://anilist.co/api/v2/oauth/pin`, enter its client ID in Settings → AniList sync, authorize at AniList, and paste the resulting access token inside the app. Never share the token or client secret in chat or GitHub.
- The device Keychain stores the token; it is not exposed to source scripts. Explicit user-confirmed progress updates read the existing list entry again before writing, disallow decreases and episode-count overflow, and do not send existing status or scores. This is manual synchronization, not automatic episode matching or bulk watchlist storage.
- Search/filter the media library, mark favorites, mark watched or reset progress, view progress, and confirm before removing media. The existing direct-file offline download path is preserved; HLS offline downloads are not implemented.
- Unit tests validate auth URL, progress checks and title decoding; a separate live public search smoke test is attempted in CI. Authenticated sync requires device testing with the user's personal AniList authorization.

## 0.11.0
- Removed AniList login and API integration; automatically remove any legacy AniList access token from Keychain and client ID from defaults. Local data remains.
- Stable local episode identity (source + series reference + episode reference + language) independent of stream URL or quality; save episode progress and mark completion at 95%.
- Saved series watchlist, chronological episode filter, continue to next uncompleted available episode, reopen series through source review, and discovery feed pagination.
- Native AVFoundation HLS download tasks, persistent system-provided asset locations, progress, cancellation and background task restoration. Only download authorized VOD media. DRM/live streams may fail; downloaded media selection and physical-device offline playback require testing. Direct file downloads remain supported.
- Existing source compatibility boundaries remain; external publisher-signed proprietary binaries are not automatically executed.

## 0.12.0
- Remember explicitly reviewed permissions bound to an exact module digest. Enable remembered sources in a deliberate one-tap action each app session; invalid or replaced packages cannot inherit permissions.
- Optional exact HTTPS metadata endpoints with variable query parameters or directory-prefix routes (safe path segments only). Optional exact JSON POST endpoint permission, 16 KiB bounded JSON object/array body. Signed grants retain prior GET-only rules. No credentials, redirects, wildcard hosts or arbitrary headers; public DNS check is not DNS pinning.
- Original Dynamic Demo fixture uses changing query strings and quality alternatives. JSON POST authorization is unit/policy tested, not tested against a real third-party POST API.
- Global source discovery page, source-level watchlist saves, bundled demo installation, dedicated downloads center with history-preserving removal, and player seek bar, ±10-second jumps and remembered playback speed.
- Synthetiq's catalogue exposes video module metadata and vendor-specific compatibility flags. No proprietary module execution or vendor signature verification is claimed.

### 0.13.0 — Cinematic library and episode continuation
- Full-screen player, configurable skip interval, local audio/subtitle preferences and explicit next-episode action, with optional autoplay only on actual player completion.
- Next episode resolves fresh from the same authorized source and keeps the current language; exact quality label is reused when available, otherwise the first approved option is used.
- Home shelves, discovery grid, source filter, recent local searches and sorted library. Media tools remain available. No remote artwork is loaded from unreviewed modules.
- Third-party runtime compatibility is still limited to supported contract packages and reviewed permissions; no claim that vendor-specific packages run universally.

### 0.14.0 — Source and playback integration
- Standard fetch and CommonJS-style exports through the existing reviewed bridge; no direct web requests, arbitrary credentials or redirects.
- Session-only catalogue cache (two minutes), preferred source ordering, optional year/genre/status and explicitly approved static artwork.
- Queue direct media downloads, hand HLS downloads to AVFoundation, retain pending work for explicit resume after relaunch, and resolve up to three unwatched episodes for offline saving.
- Local SRT/WebVTT overlays with timing offset, and one authorized alternative-stream recovery attempt on playback failure.
- Vendor-specific package compatibility is not established; all previous URL and runtime permissions remain.

### 0.15.0 — Integrated repository and package formats
- Synthetiq catalogue is imported on first launch (cached on success; removable and re-addable); live refreshed with category, recommendation, language and installation filters.
- Flat ZIP modules and older single-folder packages are validated with checksum and manifest identity checks. Multi-install saves up to eight selected packages inactive; each receives its own permissions before execution.
- Larger code reviews use pages; reviewed modules can use capped parallel metadata requests and direct video URL routes explicitly granted by the user.
- The live external package test verifies representative real package digests and manifest schemas, not streaming compatibility. Custom stream headers, live-specific runtimes, credentials and arbitrary HLS remain unsupported.

### 0.15.1 — Source troubleshooting
- Separates request-denial causes, identifies the affected public host without query values, and provides an explicit review flow for a suggested GET/HEAD endpoint.
- Loads details and episodes independently, retains successful results, and supports retrying a title.
- Classifies WebKit JavaScript exceptions without exposing script-controlled error strings; standard fetch exposes the response URL and CommonJS default exports are supported.
- Accept supports bounded standard MIME negotiation. Credential, custom playback header, redirect and streaming restrictions remain unchanged. Repository installation does not establish runtime or playback compatibility with external packages.

### 0.15.2 — Combined catalogue diagnostics
- Search, Discover and Source Health preserve request diagnostics and expose an explicit permission review link for locally reviewed sources.
- Reports a bridge error even if a module catches it and returns an empty catalogue; partial results remain visible. Empty or degraded results are not cached.
- No package, request, media or publisher authorization restrictions are relaxed.

### 0.20.0 — Source runtime and native media milestone
- Retains module state within each isolated WebKit instance; CommonJS receiver binding, wrapped result arrays, Request/Headers compatibility, relative URL resolution and language negotiation. All requests still use the reviewed bridge.
- Optional manifest config.requestedPermissions provides explicit metadataURLs, metadataRoutes, jsonPostURLs, mediaURLs and mediaRoutes for review. Saving a module opens review directly and approving enables the source. The original pinned signed demo is now available with one tap on Home.
- Approved exact direct-file requests can use explicitly reviewed Accept / Accept-Language values. Files with approved headers are downloaded before playback; no arbitrary headers, credentials, origin/referrer impersonation or redirect forwarding. The bounded direct download transport validates actual video using AVFoundation before publishing an offline file.
- Approved artwork accepts public GET-scoped image URLs, HLS validator understands additional discontinuity/date tags without relaxing exact immutable graph requirements, and catalogue UI uses a glass background and richer result rows.
- CI exercises original repository import, verified package, signed grant, runtime discovery/search, episodes, media resolution, download, byte equality and native frame decoding. The header transfer uses the same original media with an explicit reviewed grant. External provider playback is not claimed.
