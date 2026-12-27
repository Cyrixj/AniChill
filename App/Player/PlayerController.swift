import AVFoundation
import AVKit
import LibraryCore
import MediaCore
import MediaPlayer
import Observation
import SourceEngine
import UIKit

/// Plays one episode at a time and recovers on its own when a stream stalls,
/// expires or fails.
@MainActor @Observable
final class PlayerController: NSObject {
    // What the screen shows.
    private(set) var item: PlaybackItem?
    private(set) var phase = PlayerPhase.idle
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var buffered: Double = 0
    private(set) var isLive = false
    private(set) var isOffline = false
    private(set) var candidates: [StreamCandidate] = []
    private(set) var current: StreamCandidate?
    private(set) var variantHeights: [Int] = []
    private(set) var currentHeight: Int?
    private(set) var audioOptions: [AudioOption] = []
    private(set) var selectedAudio: Int?
    private(set) var subtitleOptions: [SubtitleChoice] = [.off]
    private(set) var selectedSubtitle = SubtitleChoice.off
    private(set) var subtitleText: String?
    private(set) var skip: SkipRange?
    private(set) var notice: String?
    private(set) var isPictureInPictureActive = false
    private(set) var canPictureInPicture = false
    /// Shape of the picture, once known.
    private(set) var videoSize = CGSize.zero
    /// Captions from inside the stream, drawn by the app while the enhanced
    /// picture covers the system's own.
    private(set) var caption: String?
    private(set) var isEnhancing = false
    /// What is on screen now; the phone can step down from the chosen level.
    private(set) var enhanceLevel = EnhanceLevel.off
    /// Leaves the left half as it came, to judge the difference.
    var comparesPicture = false {
        didSet {
            guard comparesPicture != oldValue else { return }
            compareSplit = 0.5
            enhancer.split = comparesPicture ? 0.5 : 0
        }
    }
    /// Where the line between before and after stands, from 0 to 1.
    var compareSplit = 0.5 { didSet { if comparesPicture { enhancer.split = Float(compareSplit) } } }
    /// Counts down once an episode has ended and another follows.
    private(set) var nextCountdown: Int?
    var isPresented = false
    var quality: QualityPreference = .auto
    var subtitleDelay: Double = 0
    var fillsScreen = false {
        didSet { surface.playerLayer.videoGravity = fillsScreen ? .resizeAspectFill : .resizeAspect; placeEnhancer() }
    }

    // Supplied by the app.
    @ObservationIgnored var resolve: (@MainActor (PlaybackItem, _ refresh: Bool) async throws -> ResolvedEpisode)?
    @ObservationIgnored var neighbour: (@MainActor (PlaybackItem, _ offset: Int) async -> PlaybackItem?)?
    @ObservationIgnored var alternative: (@MainActor (PlaybackItem, _ tried: Set<String>) async -> PlaybackItem?)?
    @ObservationIgnored var saveProgress: (@MainActor (PlaybackItem, _ position: Double, _ duration: Double, _ finished: Bool) -> Void)?
    @ObservationIgnored var savedPosition: (@MainActor (PlaybackItem) async -> Double?)?
    @ObservationIgnored var skipMarks: (@MainActor (PlaybackItem, _ duration: Double) async -> [SkipRange])?

    @ObservationIgnored let surface = PlayerSurfaceView()
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored let enhancer = PictureEnhancer()
    @ObservationIgnored let levels = SystemLevels()
    @ObservationIgnored private var isBoosted = false
    @ObservationIgnored private var captionOutput: AVPlayerItemLegibleOutput?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservers: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var optionsTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    /// The line under the show's name, with the episode's name when it is known.
    @ObservationIgnored var describe: (PlaybackItem) -> String = { $0.subheading }
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    @ObservationIgnored private var ladder = RecoveryLadder()
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var triedModules: Set<String> = []
    /// Openings and endings, also marked on the timeline.
    private(set) var skips: [SkipRange] = []
    @ObservationIgnored private var skipped: Set<SkipRange> = []
    @ObservationIgnored private var externalSubtitles: [ExternalSubtitle] = []
    @ObservationIgnored private var subtitleTrack: SubtitleTrack?
    @ObservationIgnored private var carriedSubtitle: SubtitleChoice?
    @ObservationIgnored private var audioGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var textGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var wantsToPlay = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var startAt: Double?
    /// Position to reach before the current item may play.
    @ObservationIgnored private var pendingStart: Double?
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private var frozenSince: Date?
    @ObservationIgnored private var healthySince: Date?
    @ObservationIgnored private var isSeeking = false
    /// How long a freeze lasts before recovery starts. Tests shorten these.
    @ObservationIgnored var stallLimit: TimeInterval = 9
    @ObservationIgnored var startLimit: TimeInterval = 20

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
        surface.playerLayer.player = player
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: surface.playerLayer)
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
            pip?.delegate = self
        }
        observers.append(player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.syncPhase() } })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        observers.append(player.observe(\.isExternalPlaybackActive) { [weak self] _, _ in Task { @MainActor in self?.syncEnhancer() } })
        surface.layer.addSublayer(enhancer.layer)
        surface.onLayout = { [weak self] in self?.placeEnhancer() }
        enhancer.onTrouble = { [weak self] trouble in
            guard let self else { return }
            if trouble == .steppedDown { enhanceLevel = .light } else { stopEnhancing() }
            switch trouble {
            case .steppedDown: show(notice: "Enhance set to Light to keep playback smooth")
            case .unsupported: show(notice: "This video can't be enhanced")
            case .tooSlow: show(notice: "Enhance turned off to keep playback smooth")
            case .tooHot: show(notice: "Enhance turned off to let the phone cool down")
            }
        }
        observeInterruptions()
        configureRemoteCommands()
    }

    // MARK: Enhanced picture

    func setEnhance(_ level: EnhanceLevel) {
        settings.enhanceLevel = level
        if level == .off { stopEnhancing(); return }
        enhanceLevel = level
        if isEnhancing { enhancer.level = level } else { startEnhancing() }
    }

    private func startEnhancing() {
        guard settings.enhanceLevel != .off, let playerItem = player.currentItem, !isEnhancing else { return }
        isEnhancing = true
        enhanceLevel = settings.enhanceLevel
        enhancer.level = enhanceLevel
        let output = AVPlayerItemLegibleOutput()
        output.suppressesPlayerRendering = true
        output.setDelegate(self, queue: .main)
        playerItem.add(output)
        captionOutput = output
        syncEnhancer()
        placeEnhancer()
        enhancer.start(playerItem)
    }

    private func stopEnhancing() {
        if let captionOutput { player.currentItem?.remove(captionOutput) }
        captionOutput = nil
        caption = nil
        isEnhancing = false
        enhanceLevel = .off
        comparesPicture = false
        enhancer.stop()
    }

    /// The enhanced picture exists only on this screen.
    private func syncEnhancer() { enhancer.isSuspended = player.isExternalPlaybackActive || isPictureInPictureActive }

    private func placeEnhancer() {
        let area = surface.bounds
        guard videoSize.width > 0, videoSize.height > 0, area.width > 0 else { return }
        let fit = area.width / videoSize.width, other = area.height / videoSize.height
        let scale = fillsScreen ? max(fit, other) : min(fit, other)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        enhancer.place(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height),
                       scale: surface.window?.screen.scale ?? surface.traitCollection.displayScale)
    }

    // MARK: Opening

    func open(_ item: PlaybackItem, at start: Double? = nil) {
        if self.item != nil { store(finished: false) }
        UIApplication.shared.isIdleTimerDisabled = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? AVAudioSession.sharedInstance().setActive(true)
        isPresented = true
        triedModules = [item.moduleId]
        quality = settings.streamQuality
        begin(item, at: start)
    }

    private func begin(_ item: PlaybackItem, at start: Double?) {
        teardownItem()
        self.item = item
        position = start ?? 0
        duration = 0
        buffered = 0
        failed = []
        ladder = RecoveryLadder()
        skips = []
        skipped = []
        subtitleDelay = 0
        startAt = start
        wantsToPlay = true
        load(refresh: false, message: "Finding a stream on \(item.sourceName)")
        startWatchdog()
        updateNowPlaying()
    }

    private func load(refresh: Bool, message: String) {
        guard let item, let resolve else { return }
        phase = .preparing(message)
        loading?.cancel()
        loading = Task {
            do {
                if refresh, ladder.refreshes > 1 { try await Task.sleep(nanoseconds: 3_000_000_000) }
                if startAt == nil { startAt = await savedPosition?(item) }
                let resolved = try await resolve(item, refresh)
                guard !Task.isCancelled else { return }
                candidates = StreamPlanner.order(resolved.candidates, preference: quality, failed: refresh ? [] : failed)
                externalSubtitles = resolved.subtitles
                isLive = resolved.isLive
                isOffline = resolved.isOffline
                skips = resolved.skips
                guard let first = candidates.first else {
                    await tryAnotherSource(reason: "\(item.sourceName) has no stream for this episode.")
                    return
                }
                play(first)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                await tryAnotherSource(reason: error.localizedDescription)
            }
        }
    }

    private func play(_ candidate: StreamCandidate) {
        teardownItem()
        current = candidate
        hasStarted = false
        frozenSince = Date()
        phase = .preparing("Opening the stream")
        var options: [String: Any] = [:]
        if !candidate.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = candidate.headers }
        let asset = AVURLAsset(url: candidate.url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.audioTimePitchAlgorithm = .timeDomain
        apply(quality, to: playerItem)
        observe(playerItem)
        player.replaceCurrentItem(with: playerItem)
        startEnhancing()
        // Playback waits for the start position; see `prepareStart`.
        if let startAt, startAt > 1, !isLive {
            pendingStart = startAt
            position = startAt
        } else {
            pendingStart = nil
            if wantsToPlay { startPlaying() }
        }
        loadOptions(asset, playerItem, candidate)
    }

    private func observe(_ playerItem: AVPlayerItem) {
        itemObservers = [
            playerItem.observe(\.status) { [weak self] item, _ in
                let status = item.status, error = item.error
                Task { @MainActor in self?.statusChanged(status, error, for: item) }
            },
            playerItem.observe(\.presentationSize) { [weak self] item, _ in
                let size = item.presentationSize, height = Int(size.height)
                Task { @MainActor in
                    guard let self, self.player.currentItem === item, height > 0 else { return }
                    self.currentHeight = height
                    self.videoSize = size
                    self.placeEnhancer()
                }
            }
        ]
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.streamFailed(error) }
        })
    }

    private func teardownItem() {
        itemObservers.forEach { $0.invalidate() }
        itemObservers = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        optionsTask?.cancel()
        subtitleTask?.cancel()
        countdownTask?.cancel()
        nextCountdown = nil
        audioGroup = nil
        textGroup = nil
        audioOptions = []
        selectedAudio = nil
        subtitleOptions = [.off]
        selectedSubtitle = .off
        subtitleTrack = nil
        subtitleText = nil
        variantHeights = []
        currentHeight = nil
        skip = nil
        stopEnhancing()
        player.replaceCurrentItem(with: nil)
    }

    func close() {
        store(finished: false)
        loading?.cancel()
        watchdog?.cancel()
        wantsToPlay = false
        if isPictureInPictureActive { pip?.stopPictureInPicture() }
        player.pause()
        teardownItem()
        candidates = []
        current = nil
        item = nil
        phase = .idle
        isPresented = false
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Controls

    func togglePlay() { wantsToPlay ? pause() : resume() }

    func resume() {
        if case .failed = phase { retry(); return }
        if phase == .finished { seek(to: 0) }
        wantsToPlay = true
        frozenSince = Date()
        if pendingStart == nil { startPlaying() }
        syncPhase()
    }

    func pause() {
        wantsToPlay = false
        player.pause()
        store(finished: false)
        syncPhase()
    }

    private func startPlaying() {
        player.defaultRate = Float(isLive ? 1 : settings.playbackSpeed)
        player.play()
    }

    /// Double speed for as long as a finger is held down. The chosen speed stays.
    func setBoost(_ isOn: Bool) {
        guard isOn != isBoosted else { return }
        isBoosted = isOn
        guard wantsToPlay, player.timeControlStatus != .paused else { return }
        // Setting the rate alone lets iOS wait until it has buffered more.
        player.playImmediately(atRate: isOn ? 2 : Float(isLive ? 1 : settings.playbackSpeed))
    }

    func setSpeed(_ speed: Double) {
        settings.playbackSpeed = speed
        player.defaultRate = Float(speed)
        if wantsToPlay, player.timeControlStatus != .paused { player.rate = Float(speed) }
        updateNowPlaying()
    }

    func seek(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        guard !isLive || duration > 0 else { return }
        let target = min(max(0, seconds), duration > 0 ? max(0, duration - 0.5) : seconds)
        position = target
        if pendingStart != nil {
            // Still opening: start from the new place instead.
            pendingStart = target
            startAt = target
            return
        }
        isSeeking = true
        frozenSince = Date()
        countdownTask?.cancel()
        nextCountdown = nil
        let slack = CMTime(seconds: 0.4, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { [weak self] done in
            Task { @MainActor in
                guard done, let self else { return }
                self.isSeeking = false
                if self.phase == .finished { self.phase = .paused }
                if self.wantsToPlay { self.startPlaying() }
                self.updateNowPlaying()
            }
        }
    }

    func skipCurrentRange() {
        guard let skip else { return }
        skipped.insert(skip)
        seek(to: skip.end)
        self.skip = nil
    }

    func retry() {
        guard let item else { return }
        failed = []
        triedModules = [item.moduleId]
        ladder = RecoveryLadder()
        startAt = position > 1 ? position : nil
        wantsToPlay = true
        load(refresh: true, message: "Getting a fresh stream")
        startWatchdog()
    }

    func select(_ candidate: StreamCandidate) {
        guard candidate != current else { return }
        failed.remove(candidate.id)
        ladder.movedOn()
        reopen(candidate)
    }

    /// Loads a stream at the current position and keeps the chosen subtitles.
    private func reopen(_ candidate: StreamCandidate) {
        startAt = position > 1 ? position : startAt
        carriedSubtitle = selectedSubtitle
        play(candidate)
    }

    func setQuality(_ preference: QualityPreference, remember: Bool = true) {
        quality = preference
        if remember { settings.streamQuality = preference }
        guard let current, let playerItem = player.currentItem else { return }
        if current.isHLS && !variantHeights.isEmpty {
            let limit = preference.maxHeight ?? .max
            let target = variantHeights.first { $0 <= limit } ?? variantHeights.last
            if preference == .auto || target == currentHeight || isLive {
                apply(preference, to: playerItem)
            } else {
                // Video already buffered keeps its old quality, so reopen here.
                reopen(current)
            }
            return
        }
        // Separate files per quality: move to the one that fits.
        let ordered = StreamPlanner.order(candidates, preference: preference, failed: failed)
        candidates = ordered
        if let best = ordered.first, best != current { select(best) }
    }

    private func apply(_ preference: QualityPreference, to playerItem: AVPlayerItem) {
        switch preference {
        case .auto:
            playerItem.preferredMaximumResolution = .zero
            playerItem.preferredPeakBitRate = 0
        case .height(let height):
            // Wide films are shorter than 16:9, so width decides as well.
            playerItem.preferredMaximumResolution = CGSize(width: Double(height) * 16 / 9 + 2, height: Double(height) + 2)
        }
    }

    func setAudioTrack(_ track: AudioTrack) {
        guard var next = item, next.audio != track else { return }
        store(finished: false)
        next.audio = track
        settings.preferredAudio = track
        begin(next, at: position)
    }

    /// Moves to another source at the same episode and position.
    func switchTo(_ replacement: PlaybackItem) {
        let resumeAt = position
        store(finished: false)
        triedModules.insert(replacement.moduleId)
        begin(replacement, at: resumeAt > 1 ? resumeAt : nil)
    }

    /// Opens an episode picked from the list, at its own saved place.
    func playEpisode(_ next: PlaybackItem) {
        guard next.episode.ref != item?.episode.ref else { return }
        store(finished: false)
        loading?.cancel()
        triedModules = [next.moduleId]
        begin(next, at: nil)
    }

    func playNeighbour(_ offset: Int) {
        guard let item else { return }
        countdownTask?.cancel()
        nextCountdown = nil
        store(finished: false)
        loading?.cancel()
        phase = .preparing(offset > 0 ? "Loading the next episode" : "Loading the previous episode")
        loading = Task {
            guard let next = await neighbour?(item, offset), !Task.isCancelled else {
                if !Task.isCancelled {
                    show(notice: offset > 0 ? "This is the latest episode here." : "This is the first episode.")
                    syncPhase()
                }
                return
            }
            triedModules = [next.moduleId]
            begin(next, at: nil)
        }
    }

    func togglePictureInPicture() {
        guard let pip else { return }
        pip.isPictureInPictureActive ? pip.stopPictureInPicture() : pip.startPictureInPicture()
    }

    // MARK: Tracks

    private func loadOptions(_ asset: AVURLAsset, _ playerItem: AVPlayerItem, _ candidate: StreamCandidate) {
        optionsTask = Task {
            async let audible = try? asset.loadMediaSelectionGroup(for: .audible)
            async let legible = try? asset.loadMediaSelectionGroup(for: .legible)
            let (audio, text) = await (audible, legible)
            guard !Task.isCancelled, player.currentItem === playerItem else { return }
            audioGroup = audio
            textGroup = text
            audioOptions = (audio?.options ?? []).enumerated().map { AudioOption(id: $0.offset, name: $0.element.displayName, language: $0.element.extendedLanguageTag) }
            if let audio {
                if let wanted = settings.audioLanguage?.prefix(2).lowercased(),
                   let index = audioOptions.first(where: { $0.language?.lowercased().hasPrefix(wanted) == true })?.id {
                    playerItem.select(audio.options[index], in: audio)
                }
                selectedAudio = playerItem.currentMediaSelection.selectedMediaOption(in: audio).flatMap { audio.options.firstIndex(of: $0) }
            }
            var choices: [SubtitleChoice] = [.off]
            for (index, option) in (text?.options ?? []).enumerated() where !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) {
                choices.append(.embedded(index, name: option.displayName, language: option.extendedLanguageTag))
            }
            choices += externalSubtitles.map(SubtitleChoice.external)
            subtitleOptions = choices
            let carried = carriedSubtitle
            carriedSubtitle = nil
            if let carried, choices.contains(carried) {
                selectSubtitle(carried, remember: false)
            } else if settings.subtitlesOn, choices.count > 1 {
                let real = choices.dropFirst()
                selectSubtitle(SubtitleChoice.best(of: Array(real), name: settings.subtitleName, language: settings.subtitleLanguage) ?? (externalSubtitles.isEmpty ? .off : real.first!), remember: false)
            } else {
                selectSubtitle(.off, remember: false)
            }

            if candidate.isHLS, !candidate.url.isFileURL { await inspect(candidate, playerItem) }
            await loadSkipMarks()
        }
    }

    private func inspect(_ candidate: StreamCandidate, _ playerItem: AVPlayerItem) async {
        var request = URLRequest(url: candidate.url, timeoutInterval: 15)
        candidate.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        guard let (data, response) = try? await URLSession.shared.data(for: request), data.count < 2_000_000,
              let playlist = HLSPlaylist(String(decoding: data, as: UTF8.self), base: response.url ?? candidate.url),
              !Task.isCancelled, player.currentItem === playerItem else { return }
        variantHeights = playlist.qualities.compactMap(\.height)
        if playlist.isLive { isLive = true }
    }

    private func loadSkipMarks() async {
        guard skips.isEmpty, !isLive, let item else { return }
        for _ in 0..<40 where duration <= 0 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
        }
        guard duration > 0, let marks = await skipMarks?(item, duration), !Task.isCancelled, self.item == item else { return }
        skips = marks
    }

    func selectAudio(_ option: AudioOption) {
        guard let audioGroup, let playerItem = player.currentItem, audioGroup.options.indices.contains(option.id) else { return }
        playerItem.select(audioGroup.options[option.id], in: audioGroup)
        selectedAudio = option.id
        settings.audioLanguage = option.language
    }

    func selectSubtitle(_ choice: SubtitleChoice, remember: Bool = true) {
        subtitleTask?.cancel()
        subtitleTrack = nil
        subtitleText = nil
        selectedSubtitle = choice
        if remember {
            settings.subtitlesOn = choice != .off
            if choice != .off {
                // The language first: changing it clears the name.
                if let code = choice.languageCode { settings.subtitleLanguage = code }
                settings.subtitleName = choice.plainName
            }
        }
        if let textGroup, let playerItem = player.currentItem {
            if case .embedded(let index, _, _) = choice { playerItem.select(textGroup.options[index], in: textGroup) } else { playerItem.select(nil, in: textGroup) }
        }
        if case .external(let subtitle) = choice {
            subtitleTask = Task {
                let track = await Self.fetch(subtitle)
                guard !Task.isCancelled else { return }
                if let track { subtitleTrack = track } else { show(notice: "Those subtitles couldn't be loaded.") }
            }
        }
    }

    /// Adds a subtitle file the viewer picked from Files.
    func addSubtitle(file: URL) {
        let allowed = file.startAccessingSecurityScopedResource()
        defer { if allowed { file.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: file), data.count < 5_000_000, SubtitleTrack(data: data) != nil else {
            show(notice: "That file isn't a subtitle format AniChill can read.")
            return
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + file.lastPathComponent)
        guard (try? data.write(to: copy)) != nil else { return }
        let subtitle = ExternalSubtitle(url: copy, label: file.deletingPathExtension().lastPathComponent)
        externalSubtitles.append(subtitle)
        subtitleOptions.append(.external(subtitle))
        selectSubtitle(.external(subtitle))
    }

    private static func fetch(_ subtitle: ExternalSubtitle) async -> SubtitleTrack? {
        if subtitle.url.isFileURL { return (try? Data(contentsOf: subtitle.url)).flatMap(SubtitleTrack.init(data:)) }
        var request = URLRequest(url: subtitle.url, timeoutInterval: 20)
        subtitle.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        guard let (data, _) = try? await URLSession.shared.data(for: request), data.count < 5_000_000 else { return nil }
        return SubtitleTrack(data: data)
    }

    // MARK: Progress

    private func tick(_ seconds: Double) {
        guard let playerItem = player.currentItem, seconds.isFinite else { return }
        let length = playerItem.duration.seconds
        // AVPlayer shortens a stream whose later parts are missing, so the longest
        // length seen is the real one.
        if length.isFinite, length > 0 { duration = isLive ? length : max(duration, length) }
        if let range = playerItem.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(player.currentTime()) }) { buffered = range.end.seconds }
        guard !isSeeking, pendingStart == nil, playerItem.status == .readyToPlay else { return }
        if abs(seconds - position) > 0.05 {
            position = seconds
            frozenSince = nil
        }
        if let subtitleTrack {
            let text = subtitleTrack.text(at: seconds - subtitleDelay)
            if text != subtitleText { subtitleText = text }
        }
        updateSkip(seconds)
        if Date().timeIntervalSince(lastSaved) > 5, player.timeControlStatus == .playing { store(finished: false) }
    }

    private func updateSkip(_ seconds: Double) {
        let active = skips.first { $0.contains(seconds) && !skipped.contains($0) }
        guard active != skip else { return }
        skip = active
        if let active, active.kind != .outro, settings.autoSkipIntro { skipCurrentRange() }
    }

    private func store(finished: Bool) {
        guard let item, !isLive, duration > 0, position > 2 || finished else { return }
        lastSaved = Date()
        saveProgress?(item, finished ? duration : position, duration, finished)
        updateNowPlaying()
    }

    private func reachedEnd() {
        guard !isLive else { return }
        // Some streams end early when their server drops out.
        if duration > 0, position < duration * 0.95, duration - position > 10 {
            streamFailed(nil)
            return
        }
        store(finished: true)
        phase = .finished
        wantsToPlay = false
        guard settings.autoplayNext, let item, let neighbour else { return }
        countdownTask = Task {
            guard await neighbour(item, 1) != nil else { return }
            for left in stride(from: 6, to: 0, by: -1) {
                guard !Task.isCancelled else { return }
                nextCountdown = left
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            nextCountdown = nil
            playNeighbour(1)
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        nextCountdown = nil
    }

    // MARK: Recovery

    private func syncPhase() {
        switch phase {
        case .failed, .finished, .idle: return
        case .preparing where !hasStarted && player.timeControlStatus != .playing: return
        default: break
        }
        guard player.currentItem != nil else { return }
        switch player.timeControlStatus {
        case .playing:
            hasStarted = true
            phase = .playing
        case .waitingToPlayAtSpecifiedRate: phase = wantsToPlay ? .buffering : .paused
        case .paused: phase = wantsToPlay ? .buffering : .paused
        @unknown default: break
        }
        updateNowPlaying()
    }

    private func statusChanged(_ status: AVPlayerItem.Status, _ error: Error?, for playerItem: AVPlayerItem) {
        guard player.currentItem === playerItem else { return }
        switch status {
        case .failed: streamFailed(error)
        case .readyToPlay:
            if let start = pendingStart {
                prepareStart(start, playerItem)
                return
            }
            if !wantsToPlay {
                hasStarted = true
                phase = .paused
            }
        default: break
        }
    }

    /// Seeks once the item is ready, then plays. Seeking earlier can leave an
    /// HLS stream waiting for good.
    private func prepareStart(_ start: Double, _ playerItem: AVPlayerItem) {
        let length = playerItem.duration.seconds
        let target = length.isFinite && length > 0 ? min(start, max(0, length - 1)) : start
        playerItem.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === playerItem else { return }
                self.pendingStart = nil
                if self.wantsToPlay { self.startPlaying() } else {
                    self.hasStarted = true
                    self.phase = .paused
                }
            }
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task {
            var last = position
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                check(movedSince: last)
                last = position
            }
        }
    }

    private func check(movedSince last: Double) {
        guard wantsToPlay, player.currentItem != nil, phase != .finished else {
            frozenSince = nil
            healthySince = nil
            return
        }
        if case .failed = phase { return }
        if position != last {
            frozenSince = nil
            if healthySince == nil { healthySince = Date() }
            if let healthySince, Date().timeIntervalSince(healthySince) > 45 { ladder.recovered() }
            return
        }
        healthySince = nil
        guard let since = frozenSince else {
            frozenSince = Date()
            return
        }
        guard Date().timeIntervalSince(since) > (hasStarted ? stallLimit : startLimit) else { return }
        frozenSince = Date()
        guard hasStarted else {
            streamFailed(URLError(.timedOut))
            return
        }
        let lowerable = current?.isHLS == true && variantHeights.contains { $0 < currentHeight ?? 0 }
        perform(ladder.stalled(canLower: lowerable, hasAlternative: nextCandidate != nil, canRefresh: !isOffline), error: URLError(.timedOut))
    }

    private var nextCandidate: StreamCandidate? {
        candidates.first { $0 != current && !failed.contains($0.id) }
    }

    private func streamFailed(_ error: Error?) {
        if case .failed = phase { return }
        let step = ladder.failed(startedPlaying: hasStarted, hasAlternative: nextCandidate != nil, canRefresh: !isOffline)
        perform(step, error: error)
    }

    private func perform(_ step: RecoveryLadder.Step, error: Error?) {
        let resumeAt = position > 1 && !isLive ? position : startAt
        switch step {
        case .nudge:
            if isLive { player.seek(to: .positiveInfinity) } else {
                player.seek(to: CMTime(seconds: position + 0.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 1))
            }
            startPlaying()
        case .lowerQuality:
            if let playerItem = player.currentItem, let lower = variantHeights.first(where: { $0 < currentHeight ?? .max }) {
                show(notice: "Slow connection — using \(lower)p")
                apply(.height(lower), to: playerItem)
                startPlaying()
            }
        case .reload:
            guard let current else { return }
            startAt = resumeAt
            play(current)
        case .refresh:
            startAt = resumeAt
            ladder.movedOn()
            failed = []
            load(refresh: true, message: "Getting a fresh stream")
        case .nextCandidate:
            if let current { failed.insert(current.id) }
            guard let next = nextCandidate else { return perform(.refresh, error: error) }
            startAt = resumeAt
            ladder.movedOn()
            show(notice: "Trying another stream")
            play(next)
        case .giveUp:
            startAt = resumeAt
            let reason = PlaybackProblem.message(for: error)
            loading?.cancel()
            loading = Task { await tryAnotherSource(reason: reason) }
        }
    }

    /// Last resort: the same episode from the next source in the user's order.
    private func tryAnotherSource(reason: String) async {
        guard let item else { return }
        if settings.tryOtherSources, !isOffline, let alternative {
            phase = .preparing("Checking your other sources")
            if let next = await alternative(item, triedModules), !Task.isCancelled {
                triedModules.insert(next.moduleId)
                let resumeAt = position > 1 ? position : startAt
                show(notice: "Switched to \(next.sourceName)")
                begin(next, at: resumeAt)
                return
            }
            if Task.isCancelled { return }
        }
        player.pause()
        phase = .failed(reason)
    }

    func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: System integration

    private func observeInterruptions() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self, self.item != nil else { return }
                if raw == AVAudioSession.InterruptionType.began.rawValue { self.pause() }
                else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.resume() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                // Headphones unplugged: pause rather than play aloud.
                if raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue, self?.item != nil { self?.pause() }
            }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store(finished: false) }
        }
        pipObservation = pip?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in self?.canPictureInPicture = possible }
        }
    }

    @ObservationIgnored private var pipObservation: NSKeyValueObservation?

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerController, MPRemoteCommandEvent) -> Void) {
            command.addTarget { [weak self] event in
                guard let self else { return .commandFailed }
                return MainActor.assumeIsolated {
                    guard self.item != nil else { return .noActionableNowPlayingItem }
                    action(self, event)
                    return .success
                }
            }
        }
        on(commands.playCommand) { player, _ in player.resume() }
        on(commands.pauseCommand) { player, _ in player.pause() }
        on(commands.togglePlayPauseCommand) { player, _ in player.togglePlay() }
        on(commands.nextTrackCommand) { player, _ in player.playNeighbour(1) }
        on(commands.previousTrackCommand) { player, _ in player.playNeighbour(-1) }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: settings.seekStep)]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: settings.seekStep)]
        on(commands.skipForwardCommand) { player, event in player.seek(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 10) }
        on(commands.skipBackwardCommand) { player, event in player.seek(by: -((event as? MPSkipIntervalCommandEvent)?.interval ?? 10)) }
        on(commands.changePlaybackPositionCommand) { player, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { player.seek(to: event.positionTime) }
        }
    }

    @ObservationIgnored private var artwork: (address: String, image: MPMediaItemArtwork)?

    func updateNowPlaying() {
        guard let item else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: describe(item),
            MPMediaItemPropertyArtist: item.heading,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .playing ? settings.playbackSpeed : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: isLive
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let poster = item.title.poster {
            if let artwork, artwork.address == poster { info[MPMediaItemPropertyArtwork] = artwork.image } else {
                artwork = nil
                Task {
                    guard let url = URL(string: poster), let image = await ImageLoader.shared.image(url, maxPixels: 600), self.item == item else { return }
                    artwork = (poster, MPMediaItemArtwork(boundsSize: image.size) { _ in image })
                    updateNowPlaying()
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

extension PlayerController: AVPlayerItemLegibleOutputPushDelegate {
    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString], nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        MainActor.assumeIsolated { caption = text.isEmpty ? nil : text }
    }
}

extension PlayerController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isPictureInPictureActive = true
            syncEnhancer()
            isPresented = false
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isPictureInPictureActive = false
            syncEnhancer()
            // Closed with its own ✕, not returned to the app.
            if !isPresented, item != nil { close() }
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            isPresented = true
            completionHandler(true)
        }
    }
}
