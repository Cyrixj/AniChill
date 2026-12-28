# AniChill 1.0 status

Branch `rebuild/1.0`. The 0.x release on `main` is untouched. The new app has its own identifier, `com.anichill.next`, so it installs beside the old one and doesn't share its data.

## How things were checked

| Area | Unit tests | iOS 26 Simulator, real playback | Live services | Physical device |
|---|---|---|---|---|
| Synthetiq repository import and signature check | yes | yes, through the interface | yes | not yet |
| Module contract (search, details, episodes, streams, discovery, live) | yes | yes | DW Live, Open Cinema | not yet |
| Quick Review, remembered approval, changed permissions | yes | yes | – | not yet |
| HLS and MP4 playback, tracks, captions, quality, resume | yes | yes | yes | not yet |
| Fallback, refresh, dying streams, second source | yes | yes, with deliberately broken streams | – | not yet |
| Next episode, skip buttons | – | yes, fixture times | AniSkip not exercised | not yet |
| HLS and MP4 downloads, pause, restart, offline playback | yes | yes | MP4 from the Internet Archive | not yet |
| Kitsu browsing and search | – | yes | yes | not yet |
| Episode names, pictures and air dates from Kitsu | yes | yes | yes | not yet |
| Download button in the player | – | yes, starts and shows progress | – | not yet |
| Library and restart | yes | yes | – | not yet |
| iPhone and iPad layout | – | screens open and respond | – | not yet |

"Restart" in the download tests is a new download manager on the same files. The library and playback position were checked across a real relaunch.

## Physical device reports

- 21 December 2026, owner's iPhone, 1.1.0 to 1.3.0: playback with resume (Bleach 285), Picture in Picture button shown, a 1.25 GB episode downloaded, episode names and pictures, the player's download button, and the new Library and Downloads screens. Reported as "working good" by the owner; not checked item by item.

## Needs a real iPhone or iPad

Startup speed (the simulator in CI takes 2.6 to 5.5 seconds with a debug build, which says little about a phone), Picture in Picture, AirPlay, lock screen controls, downloads continuing while the app is closed, turning to landscape, long sessions, and behaviour on mobile data.

## Not verified

- **Third-party modules other than DW Live.** The contract is implemented and tested, but most anime modules in the Synthetiq catalogue appear to use unlicensed streaming sites. They haven't been run, tuned or debugged, so none is claimed to work. The app's own source test shows where a module stops.
- **Sub and dub switching** with a live source; it's covered by fixtures only.

## Design

Version 1.1.0 uses the "Cover deck" direction (B) from the design canvas: swipeable covers on Home, a page colour and tint taken from each poster, one glass bar in the player and options beside the picture. The page colour comes from `PosterColors` and `Ambient` in `App/Design/Ambient.swift`.

## Episode names and pictures

Version 1.2.0 fills in what a source leaves out (`EpisodeGuide`). A source's own episode name comes first. Matching is by episode number, so a source that numbers a show differently from Kitsu gets the wrong name or none. Kitsu's coverage varies: Bleach has every name and picture, One Piece has names but no pictures for later episodes, and some new shows have neither. Without a picture the row shows the show's cover with the number.

## Library and downloads

Version 1.3.0 leaves Continue watching to Home only. Downloads has a new card in Library (covers of what is saved, overall progress) and a new page: storage at the top, then downloads in progress, then one card per show with each episode's picture. Downloads saved by earlier versions have no episode picture and show the cover with the number.

## Episode map and side bars

Version 1.4.0. Shows with more than 50 episodes open as a map of numbered squares (`EpisodeMap`), 49 at a time; a button switches between map and list. In landscape the player puts its buttons in the black bars beside the picture when each bar is at least 64 points wide, and over the picture otherwise (iPad, upright, filled screen, phones with a home button). Interface tests reach a long show through the debug-only `-longshow` argument, which repeats an open film.

Version 1.4.1 raises the timeline above the system's swipe area after the owner reported a conflict on his iPhone. Holding the picture for 0.3 seconds and sliding left or right moves through the episode; the jump happens on release.

## Enhanced picture

Version 1.5.0 adds an optional filter (`PictureEnhancer`): clean, sharpen, enlarge along edges, firm up lines, in Metal on every frame, off by default. It is adapted from AMD FSR 1 (see `THIRD_PARTY.md`). The normal player layer keeps running underneath, so picture in picture and AirPlay show the normal picture. HDR and copy-protected video are left alone. It turns itself off when the phone gets hot or a frame costs over 30 ms. Speed, heat and battery use are not measured on a real phone yet.

Version 1.8.0 has two strengths, because the owner saw very little difference. Light is the old filter with more sharpening, darker lines and a little contrast. Strong runs two small neural networks from Anime4K (Restore CNN M, and Upscale CNN x2 M up to 720p) before the last step. `Tools/make_networks.py` rewrites them for Metal; its output was compared with a reference calculation and matches to within 0.00001. Strong needs a moment to get ready, showing Light meanwhile, and steps down to Light when the phone gets hot or a frame costs over 30 ms. Viewers who had Enhance on get Strong.

## Touch controls

Version 1.6.0. On the picture: swipe up or down on the right for volume and on the left for brightness, hold the right side for double speed, hold and slide for another place in the episode. The simulator has no system volume, so only the gesture and its display are tested there. Subtitles are remembered by track name, then by language with full dialogue first; sources without a language tag are read from the track's name.

Version 1.7.0. The owner found double speed slow to start on his iPhone. It now begins after 0.15 seconds instead of 0.3 and no longer waits for more buffer; not confirmed on his phone yet. Comparing the enhanced picture has a line that follows a sideways slide, playing or paused.

Version 1.8.0, after the owner's feedback on 1.6 and 1.7. Double speed begins after 0.07 seconds, and sliding sideways no longer turns it into a search; that stays on the left side. The badge and the tap in the hand wait until 0.16 seconds so a plain tap doesn't show them, and a touch shorter than 0.25 seconds still counts as a tap.

## Looks

Version 1.8.0 adds a second look, Cinema, next to the original one (Settings, Appearance). The owner chose it from four themes on the design canvas. `Look` holds the palettes, `Theme` reads the one in use, and `Pill`, `Theme.box` and `Font.display` change shape and lettering with it. Cinema has its own Home page and tab bar; the other pages are shared. The serif is Bodoni Moda (OFL). The original look stays the default.

Version 1.9.1 replaces Cinema's text-only tab bar, which the owner found confusing, with a floating plate: an icon and a name for every tab, and solid red behind the open one.

## Premiere, the look of version 2.0

The owner asked for a complete redesign with the feel of a large streaming service and a short opening, and left the design open. Premiere is a third look beside Original and Cinema. The app opens in it once after the update (`metPremiere`); after that the choice in Settings, Appearance stands.

- Its theme is the cut through the app icon (`Blade`, 32 degrees): the opening, the loading mark, the section marker, the ranking numbers and the genre tiles use it. Nothing is taken from another service: no names, marks, sounds or artwork.
- `Intro.swift` draws the opening from the time alone, so any moment can be rendered in a test. It lasts 2.15 seconds, a tap skips it, Reduce Motion gets a fade, and Settings can turn it or its sound off. The sound follows the silent switch and stays off while other audio plays.
- Home (`PremiereHome.swift`): a spotlight that leans with the phone, a header that turns to frosted glass, Series and Movies in place, and rows that load when they are reached.
- Pages grow out of the card that opened them on iOS 18 and later (`CardOrigin`, `GrowsFromCard`).
- The show page has sections (Episodes, More like this, About). The episode map, filler marks and selecting are the shared ones.
- The player (`PremierePlayer.swift`) has a title card while a stream opens, labelled buttons, openings and endings marked on the timeline, a pause page after five seconds and a card for the next episode. Touch controls are the shared ones. The side bars stay in the other two looks.
- `ImageLoader.ready` hands out pictures already in memory at once, so nothing blinks when going back. `CADisableMinimumFrameDurationOnPhone` allows 120 Hz.

- The opening holds on the finished mark, for at most 1.8 seconds more, until Home has its shows and first covers, so it opens onto a full page.

- iPad: the show page uses the cover on a tall page and the banner on a wide one, and everything starts at the same left edge. In one run a tap on "More like this" did nothing on the iPad simulator while the banner was the header; a tap on "View details" in the Original look was lost the same way in another run, as it was once on 21 December in 1.x. Twelve repeats of both tests afterwards lost none, so the cause is unknown; it was never seen on the iPhone simulator. The header no longer takes touches, `testPremiereAnimePage` checks the sections in both orientations, and the tests print a `TREE lost tap` line if it returns. Pushing a commit with `[pad]` in its message runs only the iPad part, six times.
- Checked on the iPhone and iPad simulators only. Not seen on a real phone: 120 Hz, the leaning cover, the opening's sound and taps, and how smooth the page growing out of a card is.

CI records `PremiereTests/testMotion` on video (`screenshots/motion.mp4` on `ci-outputs`).

## The doubled speed that stayed on

Found in the motion recording of 2.0.0 and present since 1.8.0: after a double tap on the right side, SwiftUI's drag sometimes never reported the finger leaving, so the speed stayed doubled until the next touch, and that touch did nothing else. `LiftWatcher` now listens to the window's own touch events and ends the hold when the last finger leaves. `testMotion` checks it.

## Holding an episode

Version 1.8.0. Holding an episode in the list, in the map or in the player's Episodes panel offers Play and Download (or Delete download when it is saved).

## Filler episodes

Version 1.9.0, asked for by the owner. Filler gets an orange outline in the map, and an orange outline with a "Filler" label in the list and in the player. The marks are MyAnimeList's, read through Tenrai (tenrai.org; its terms allow apps and saved answers) and kept on the phone for two weeks (two days for a running show). A show without a MyAnimeList number, or a source that numbers episodes differently, has no or wrong marks. The interface tests use made-up marks; `LiveFillerTests` reads the real ones for Naruto. Jikan, the usual service for this, closed on 1 October 2026.

The app icon is now red and black, like the Cinema look.

## Known limits

- AniList was removed completely, sign-in and catalogue. Kitsu replaces it. Kitsu lists the next broadcast for only a few shows, so the schedule is short; it has no list of recently aired episodes and no recommendations, so "More like this" is based on shared genres.
- Approving a source is an acceptance of responsibility, shown on Quick Review and dated in the source's settings. Third-party modules are not bundled or preselected.
- One playback engine, AVPlayer. A second engine (KSPlayer or VLC) was considered: the module contract only delivers HLS and MP4, which AVPlayer handles with AirPlay, Picture in Picture and offline HLS. A second one would add tens of megabytes and a GPL or LGPL licence. Worth revisiting if real streams fail with "a format iOS can't play".
- A module stuck in an endless loop times out and is replaced, but its thread can't be stopped until the app closes.
- Changing HLS quality by hand reopens the stream at the same point, with a short pause.
- No tvOS target. The three libraries are free of UIKit so one can be added.
