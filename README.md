# AniChill 0.1.0 — foundation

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
- No IPA has been compiled or tested in this Linux development environment.
  CI needs to run on macOS, then a signed IPA needs testing on physical iPhone/iPad.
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
