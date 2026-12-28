import AVKit
import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI
import UniformTypeIdentifiers

struct PlayerScreen: View {
    @Environment(PlayerController.self) var player
    @Environment(AppSettings.self) var settings
    @Environment(SourceManager.self) var sources
    @Environment(AppModel.self) var model
    @Environment(DownloadManager.self) var downloads
    @State var showsControls = true
    @State var hideTask: Task<Void, Never>?
    @State var panel: PanelKind?
    @State var scrub: Double?
    @State var bounce: (forward: Bool, id: UUID)?
    @State var isLocked = false
    // Premiere only.
    @State var openedEpisode: String?
    @State var following: PlaybackItem?
    @State var showsStory = false
    @State var storyTask: Task<Void, Never>?
    @State var turns = [false: 0.0, true: 0.0]

    /// Up and down sets brightness on the left and volume on the right. Holding the
    /// right side doubles the speed; holding the left and sliding looks for a place.
    enum Touch: Equatable { case waiting, ignored, level(SystemLevels.Kind), speeding, seeking, comparing }
    @GestureState var finger: DragGesture.Value?
    @State var touch: Touch?
    @State var lift = LiftWatcher(target: nil, action: nil)
    @State var holdTimer: Task<Void, Never>?
    @State var lastHold = Date.distantPast
    @State var touchStart = Date.distantPast
    @State var drift: CGFloat = 0
    @State var splitStart: CGFloat = 0
    @State var levelStart: (value: Double, offset: CGFloat)?
    @State var hold: (from: Double, to: Double)?
    @State var level: (kind: SystemLevels.Kind, value: Double)?
    @State var showsBoost = false
    @State var readoutTask: Task<Void, Never>?
    /// The whole display, and whether the camera cutout is on its left.
    @State var screen = CGSize.zero
    @State var cutoutOnLeft = true

    enum PanelKind: String { case quality, tracks, source, episodes, more }

    /// Width of the empty bar on each side of the picture.
    var bar: CGFloat {
        let size = player.videoSize, shape = size.height > 0 ? size.width / size.height : 16 / 9
        return (screen.width - screen.height * shape) / 2
    }
    /// Controls live in the bars when a finger fits there; otherwise they go over the picture.
    var usesBars: Bool { !Theme.isPremiere && screen.width > screen.height && !player.fillsScreen && bar >= 64 }

    var tint: Color { PosterColors.shared.tint(player.item?.title.poster) }
    func open(_ kind: PanelKind) {
        hideTask?.cancel()
        withAnimation(.spring(duration: 0.38, bounce: 0.12)) { panel = kind }
    }
    func closePanel() {
        withAnimation(.spring(duration: 0.3)) { panel = nil }
        keepControls()
    }

    var body: some View {
        ZStack {
            // Measured inside ignoresSafeArea, so the size includes the edges.
            Color.black.onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0; findCutout() }.ignoresSafeArea()
            PlayerSurface(view: player.surface).ignoresSafeArea()
            if Theme.isPremiere, isOpening { openingCard.transition(.opacity) }
            subtitles
            touchLayer
            if case .failed(let reason) = player.phase { failure(reason) } else {
                if player.phase.isBusy, !Theme.isPremiere { busy }
                if Theme.isPremiere { premiereLayers } else if showsControls, !isLocked, panel == nil { if usesBars { barControls.transition(.opacity) } else { controls.transition(.opacity) } }
                if isLocked, showsControls { if Theme.isPremiere { premiereUnlock.transition(.opacity) } else { unlock } }
            }
            if isComparing, panel == nil { compareHandle; if !isLocked { compareDone } }
            if !isLocked, panel == nil { if Theme.isPremiere { premiereCorner } else { corner } }
            if let panel { sidePanel(panel) }
            if let hold { holdReadout(hold.from, hold.to).transition(.opacity) }
            if let level { if Theme.isPremiere { levelMeter(level.kind, level.value).transition(.opacity) } else { levelReadout(level.kind, level.value).transition(.opacity) } }
            if showsBoost { boostBadge.transition(.opacity) }
            if let notice = player.notice {
                Text(notice).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10).glass().frame(maxHeight: .infinity, alignment: .top).padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.22), value: showsControls)
        .animation(.easeInOut(duration: 0.25), value: player.notice)
        .statusBarHidden(!showsControls).persistentSystemOverlays(showsControls && !usesBars && !Theme.isPremiere ? .automatic : .hidden)
        .defersSystemGestures(on: usesBars || Theme.isPremiere ? .bottom : [])
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // The interface turns a moment after the device does.
            Task { try? await Task.sleep(nanoseconds: 500_000_000); findCutout() }
        }
        .task(id: player.item?.title.poster) { await PosterColors.shared.learn(player.item?.title.poster) }
        .task(id: player.item) {
            guard let item = player.item else { return }
            if Theme.isPremiere { Task { await findFollowing(item) } }
            await model.guide.load(item.title, [item.episode.number])
            player.updateNowPlaying()
        }
        .onAppear {
            player.levels.attach(to: player.surface)
            player.levels.onVolumeButton = { show(.volume, $0); clearReadouts() }
            if settings.landscapePlayer { AppDelegate.rotate(landscape: true) }
            keepControls()
        }
        .onDisappear {
            player.setBoost(false)
            player.levels.detach()
            AppDelegate.rotate(landscape: false) }
        .onChange(of: player.phase) { _, phase in
            // Premiere stays calm while it buffers; only a real stop brings the controls.
            if phase == .playing { keepControls() } else if !Theme.isPremiere || !phase.isBusy { hideTask?.cancel(); showsControls = true }
            if Theme.isPremiere { phaseChanged(phase) }
        }
        .accessibilityAction(.magicTap) { player.togglePlay() }
    }

    // MARK: Layers

    /// Options open beside the picture, which keeps playing in view.
    func sidePanel(_ kind: PanelKind) -> some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width > proxy.size.height
            PlayerPanel(kind: kind, tint: tint, close: closePanel, open: open, lock: { closePanel(); isLocked = true })
                .id(kind)
                .frame(width: isWide ? Self.panelWidth : nil)
                .frame(maxWidth: isWide ? nil : .infinity).frame(height: isWide ? nil : proxy.size.height * 0.52)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isWide ? .trailing : .bottom)
                .padding(isWide ? .vertical : .all, 14).padding(.trailing, isWide ? 6 : 0)
        }
        .transition(.move(edge: .trailing).combined(with: .opacity)).zIndex(2)
    }

    static let panelWidth: CGFloat = 372

    var touchLayer: some View {
        HStack(spacing: 0) {
            side(forward: false)
            side(forward: true)
        }
        .ignoresSafeArea()
        .gesture(MagnifyGesture().onEnded { value in withAnimation { player.fillsScreen = value.magnification > 1 } })
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($finger) { value, state, _ in state = value })
        .background {
            LiftWatch(watcher: lift) {
                // The drag gets its last movement and its own end first; this only catches a missing one.
                Task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if touch != nil, !lift.isTouched { fingerLifted() }
                }
            }
        }
        .onChange(of: finger) { _, value in
            // A late movement still belongs to its touch, but can't start a new one.
            if let value { if touch != nil || lift.isTouched { fingerMoved(value) } } else { fingerLifted() }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: touch) { _, new in new == .seeking }
        .sensoryFeedback(.impact(weight: .medium), trigger: showsBoost) { _, new in new }
    }

    // MARK: One finger on the picture

    /// Milliseconds a finger rests on the right before the speed doubles.
    static let boostDelay: UInt64 = 70

    func fingerMoved(_ value: DragGesture.Value) {
        let across = value.translation.width, up = -value.translation.height
        let onRight = value.startLocation.x > screen.width / 2
        drift = max(abs(across), abs(up))
        switch touch {
        case nil:
            guard !isLocked, panel == nil else { touch = .ignored; return }
            touch = .waiting
            touchStart = Date()
            holdTimer?.cancel()
            // While comparing, a resting finger is about to move the line.
            guard !isComparing else { return }
            // Double speed starts almost at once; a slow tap is sorted out on release.
            let speeds = onRight && player.phase == .playing && !player.isLive
            holdTimer = Task {
                try? await Task.sleep(nanoseconds: (speeds ? Self.boostDelay : 300) * 1_000_000)
                // A finger already on its way up or down is after the volume.
                if speeds, drift > 3 { try? await Task.sleep(nanoseconds: 130_000_000) }
                guard !Task.isCancelled, touch == .waiting else { return }
                held(onRight: onRight)
            }
        case .waiting:
            guard max(abs(across), abs(up)) > 12 else { return }
            holdTimer?.cancel()
            if isComparing, abs(across) >= abs(up) {
                touch = .comparing
                splitStart = splitX - across
                return
            }
            // Swipes that start at the top or bottom edge belong to the system.
            let isInside = value.startLocation.y > 44 && value.startLocation.y < screen.height - 44
            guard abs(up) > abs(across) * 1.2, isInside else { touch = .ignored; return }
            beginLevel(onRight ? .volume : .brightness, up)
        case .level(let kind):
            guard let levelStart else { return }
            let new = min(1, max(0, levelStart.value + (up - levelStart.offset) / max(1, screen.height * 0.7)))
            player.levels.set(kind, to: new)
            show(kind, new)
        case .speeding:
            // Sliding sideways does nothing here: the finger only holds the speed.
            if abs(up) > 24, abs(up) > abs(across), Date().timeIntervalSince(touchStart) < 0.45 {
                // A volume swipe that started with a short rest.
                holdTimer?.cancel()
                player.setBoost(false)
                showsBoost = false
                beginLevel(.volume, up)
            }
        case .comparing: moveSplit(to: splitStart + across)
        case .seeking:
            guard let from = hold?.from else { return }
            // Across the whole screen is a quarter of the episode, so small moves stay exact.
            let reach = min(600, max(90, player.duration * 0.25))
            hold = (from, min(max(0, player.duration - 1), max(0, from + across / max(1, screen.width) * reach)))
        case .ignored: break
        }
    }

    func beginLevel(_ kind: SystemLevels.Kind, _ up: CGFloat) {
        touch = .level(kind)
        levelStart = (player.levels.value(kind), up)
    }

    func held(onRight: Bool) {
        guard !player.isLive else { touch = .ignored; return }
        // A tap would otherwise still count when the finger lifts.
        if onRight, player.phase == .playing {
            touch = .speeding
            player.setBoost(true)
            // The badge waits a moment longer, so a plain tap doesn't flash it.
            holdTimer = Task {
                try? await Task.sleep(nanoseconds: 90_000_000)
                guard !Task.isCancelled, touch == .speeding else { return }
                withAnimation(.easeOut(duration: 0.08)) { showsBoost = true }
            }
        } else if player.duration > 0 {
            beginSeeking()
        }
    }

    func beginSeeking() {
        readoutTask?.cancel()
        touch = .seeking
        withAnimation(.easeOut(duration: 0.15)) {
            showsBoost = false
            level = nil
            hold = (player.position, player.position)
        }
    }

    /// Letting go ends whatever the finger was doing, also when iOS cuts it short.
    func fingerLifted() {
        holdTimer?.cancel()
        let was = touch
        touch = nil
        levelStart = nil
        // Shorter than this was a slow tap, which still counts as one.
        let wasTap = was == .speeding && Date().timeIntervalSince(touchStart) <= 0.25
        if was == .seeking || (was == .speeding && !wasTap) { lastHold = Date() }
        if was == .speeding { player.setBoost(false) }
        if wasTap { showsBoost = false }
        if was == .seeking, let hold, abs(hold.to - hold.from) >= 1 { player.seek(to: hold.to) }
        clearReadouts()
    }

    func show(_ kind: SystemLevels.Kind, _ value: Double) {
        readoutTask?.cancel()
        withAnimation(.easeOut(duration: 0.1)) { level = (kind, value) }
    }

    func clearReadouts() {
        readoutTask?.cancel()
        readoutTask = Task {
            let wait: UInt64 = ProcessInfo.processInfo.arguments.contains("-uitest") ? 5000 : 500
            try? await Task.sleep(nanoseconds: wait * 1_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { hold = nil; level = nil; showsBoost = false } }
        }
    }

    func levelReadout(_ kind: SystemLevels.Kind, _ value: Double) -> some View {
        HStack(spacing: 12) {
            Image(systemName: kind == .brightness ? "sun.max.fill" : value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.body.weight(.semibold)).frame(width: 26)
            ProgressLine(value: value, tint: tint).frame(width: 130)
            Text("\(Int((value * 100).rounded()))%").font(.subheadline.weight(.bold).monospacedDigit()).frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 18).frame(height: 46).background(.black.opacity(0.72), in: Pill())
        .padding(.top, 18).frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(kind == .volume ? "Volume" : "Brightness") \(Int((value * 100).rounded()))%").accessibilityIdentifier("level-readout")
    }

    var boostBadge: some View {
        HStack(spacing: 8) { Text("2×").font(.headline.weight(.heavy)); Image(systemName: "forward.fill").font(.subheadline) }
            .padding(.horizontal, 18).frame(height: 46).background(.black.opacity(0.72), in: Pill())
            .padding(.top, 18).frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
            .accessibilityElement(children: .ignore).accessibilityLabel("Double speed").accessibilityIdentifier("boost-badge")
    }

    func holdReadout(_ from: Double, _ to: Double) -> some View {
        let change = Int((to - from).rounded())
        return VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(clock(to)).font(Theme.isPremiere ? .system(size: 32, weight: .bold).monospacedDigit() : .system(size: 30, weight: .heavy).width(.expanded).monospacedDigit())
                Text((change < 0 ? "−" : "+") + clock(Double(abs(change)))).font(.headline.monospacedDigit()).foregroundStyle(Theme.link(tint))
            }
            ProgressLine(value: player.duration > 0 ? to / player.duration : 0, tint: tint).frame(width: 220)
        }
        .padding(.horizontal, 24).padding(.vertical, 16).background(.black.opacity(0.72), in: Theme.box(24))
        .allowsHitTesting(false).accessibilityElement(children: .combine).accessibilityIdentifier("hold-readout")
    }

    func side(forward: Bool) -> some View {
        Color.clear.contentShape(Rectangle())
            .overlay {
                if let bounce, bounce.forward == forward, Theme.isPremiere { SeekRipple(forward: forward, seconds: settings.seekStep).id(bounce.id).transition(.opacity) } else if let bounce, bounce.forward == forward {
                    VStack(spacing: 6) {
                        Image(systemName: forward ? "forward.fill" : "backward.fill").font(.title2)
                        Text("\(settings.seekStep) seconds").font(.caption.weight(.bold))
                    }
                    .transition(.opacity)
                }
            }
            .onTapGesture(count: 2) {
                guard !isLocked, !player.isLive, panel == nil, Date().timeIntervalSince(lastHold) > 0.4 else { return }
                player.seek(by: Double(forward ? settings.seekStep : -settings.seekStep))
                let id = UUID()
                withAnimation { bounce = (forward, id) }
                Task {
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    if bounce?.id == id { withAnimation { bounce = nil } }
                }
            }
            .onTapGesture {
                if panel != nil { closePanel(); return }
                // Lifting the finger after a hold is not a tap.
                guard Date().timeIntervalSince(lastHold) > 0.4, touch != .seeking else { return }
                if showsStory { hideStory() } else { showsControls.toggle() }
                if showsControls { keepControls() }
            }
            .accessibilityHidden(true)
    }

    // MARK: Before and after

    var isComparing: Bool { player.comparesPicture && player.isEnhancing }

    /// Where the picture sits on the display.
    var picture: CGRect {
        let size = player.videoSize
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: screen) }
        let wide = screen.width / size.width, tall = screen.height / size.height, scale = player.fillsScreen ? max(wide, tall) : min(wide, tall)
        return CGRect(x: (screen.width - size.width * scale) / 2, y: (screen.height - size.height * scale) / 2, width: size.width * scale, height: size.height * scale)
    }

    /// Moves the line, but never past the part of the picture that shows.
    func moveSplit(to x: CGFloat) {
        let left = max(0, picture.minX) + 16, right = min(screen.width, picture.maxX) - 16
        player.compareSplit = Double((min(right, max(left, x)) - picture.minX) / max(1, picture.width))
    }

    var splitX: CGFloat { picture.minX + picture.width * player.compareSplit }

    var compareHandle: some View {
        HStack(spacing: 8) {
            Text("Original").frame(width: 76, alignment: .trailing)
            Image(systemName: "chevron.left.chevron.right").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.ink).frame(width: 44, height: 44).background(.white, in: Circle())
            Text("Enhanced").frame(width: 76, alignment: .leading)
        }
        .font(.footnote.weight(.bold)).shadow(color: .black.opacity(0.8), radius: 4)
        .accessibilityElement(children: .ignore).accessibilityLabel("Before and after").accessibilityValue("\(Int(player.compareSplit * 100))% original")
        .accessibilityAdjustableAction { moveSplit(to: splitX + picture.width * ($0 == .increment ? 0.1 : -0.1)) }
        .accessibilityIdentifier("compare-handle")
        .position(x: splitX, y: picture.minY + picture.height * 0.66)
        .allowsHitTesting(false).ignoresSafeArea()
    }

    var compareDone: some View {
        Button("Done") { withAnimation { player.comparesPicture = false } }
            .font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink).padding(.horizontal, 20).frame(height: 44).background(.white, in: Pill())
            .buttonStyle(PressStyle()).accessibilityIdentifier("compare-done")
            .position(x: min(screen.width, picture.maxX) - 58, y: max(picture.minY + 38, usesBars ? 0 : 130)).ignoresSafeArea()
    }

    @ViewBuilder var subtitles: some View {
        if let text = player.subtitleText ?? player.caption {
            GeometryReader { proxy in
                Text(text).font(.system(size: max(15, min(proxy.size.width, proxy.size.height * 1.6) * 0.032) * settings.subtitleScale, weight: .semibold))
                    .multilineTextAlignment(.center).shadow(color: .black, radius: 1).shadow(color: .black.opacity(0.9), radius: 4)
                    .padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.trailing, panel != nil && proxy.size.width > proxy.size.height ? Self.panelWidth : 0)
                    .padding(.bottom, usesBars ? (showsControls && panel == nil ? 66 : 34) : showsControls && panel == nil ? 128 : 26)
            }
            .allowsHitTesting(false)
        }
    }

    var busy: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large).tint(.white)
            if case .preparing(let text) = player.phase { Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.8)) }
        }
        .allowsHitTesting(false)
    }

    func failure(_ reason: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "play.slash").font(.system(size: 38, weight: .light)).foregroundStyle(Theme.link(tint))
            Text(reason).font(.headline).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("Try again") { player.retry() }.buttonStyle(MainButtonStyle(tint: tint))
                if sources.enabled.count > 1 { Button("Other sources") { open(.source) }.buttonStyle(QuietButtonStyle()) }
                Button("Close") { player.close() }.buttonStyle(QuietButtonStyle())
            }
        }
        .padding(24)
    }

    var unlock: some View {
        Button { isLocked = false; keepControls() } label: { Label("Unlock", systemImage: "lock.open.fill").font(.headline).padding(.horizontal, 18).frame(minHeight: 48).glass(interactive: true) }
            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 30)
    }

    // MARK: Controls

    var controls: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.62), location: 0), .init(color: .clear, location: 0.32), .init(color: .clear, location: 0.58), .init(color: .black.opacity(0.78), location: 1)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 12).padding(.vertical, 12)
            if !player.phase.isBusy { transport }
        }
    }

    var topBar: some View {
        HStack(spacing: 14) {
            Button { player.close() } label: { Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).frame(width: 48, height: 48).glass(in: Pill(), interactive: true).contentShape(Pill()) }
                .buttonStyle(PressStyle()).accessibilityLabel("Close").accessibilityIdentifier("player-close")
            VStack(alignment: .leading, spacing: 2) {
                Text(player.item?.heading ?? "").font(.heading(.headline)).lineLimit(1)
                Text(player.item.map(model.line) ?? "").font(.footnote).foregroundStyle(.white.opacity(0.82)).lineLimit(1).accessibilityIdentifier("player-episode")
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                downloadButton
                if player.canPictureInPicture { control("pip.enter", "Picture in picture") { player.togglePictureInPicture() } }
                RoutePicker(tint: tint).frame(width: 46, height: 46).accessibilityLabel("AirPlay")
                control("lock", "Lock controls") { isLocked = true }
            }
            .padding(.horizontal, 4).glass(interactive: true)
        }
    }

    /// Saves the episode that is playing, then shows how far it is.
    @ViewBuilder var downloadButton: some View {
        if player.isOffline {
            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Theme.link(tint)).frame(width: 46, height: 46).accessibilityLabel("Playing the downloaded episode")
        } else if let item = player.item, !player.isLive {
            DownloadBadge(record: downloads.record(titleKey: item.title.key, episode: item.episode.number, audio: item.audio.rawValue), tint: tint, idle: .white) {
                model.download(item.title, [item.episode], module: item.moduleId, itemRef: item.itemRef, audio: item.audio)
                player.show(notice: "Added to downloads")
                keepControls()
            }
            .accessibilityIdentifier("player-download")
        }
    }

    var transport: some View {
        HStack(spacing: 26) {
            control("backward.end.fill", "Previous episode", size: 21) { player.playNeighbour(-1) }.opacity(player.isLive ? 0 : 1)
            if !player.isLive { control("gobackward.\(settings.seekStep)", "Back \(settings.seekStep) seconds", size: 30) { player.seek(by: -Double(settings.seekStep)); keepControls() } }
            Button { player.togglePlay(); keepControls() } label: {
                Image(systemName: player.phase == .playing ? "pause.fill" : player.phase == .finished ? "arrow.counterclockwise" : "play.fill").font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Theme.onTint).contentTransition(.symbolEffect(.replace)).frame(width: 86, height: 86).background(tint, in: Circle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel(player.phase == .playing ? "Pause" : "Play").accessibilityIdentifier("player-toggle")
            if !player.isLive { control("goforward.\(settings.seekStep)", "Forward \(settings.seekStep) seconds", size: 30) { player.seek(by: Double(settings.seekStep)); keepControls() } }
            control("forward.end.fill", "Next episode", size: 21) { player.playNeighbour(1) }.opacity(player.isLive ? 0 : 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 8).padding(.bottom, 34)
    }

    var bottomBar: some View {
        VStack(spacing: 0) {
            if player.isLive {
                HStack(spacing: 7) { Circle().fill(Theme.danger).frame(width: 8, height: 8); Text("Live").font(.subheadline.weight(.bold)); Spacer() }.frame(height: 34)
            } else { timeline }
            HStack(spacing: 18) {
                // Only narrow screens scroll these: a scroll view waits before
                // passing taps on, and can swallow a quick one.
                ViewThatFits(in: .horizontal) {
                    choices
                    ScrollView(.horizontal) { choices }.scrollIndicators(.hidden)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !player.isLive {
                    Menu {
                        Picker("Speed", selection: Binding { settings.playbackSpeed } set: { player.setSpeed($0) }) {
                            ForEach([2, 1.75, 1.5, 1.25, 1, 0.75, 0.5], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                        }
                    } label: { Text("\(settings.playbackSpeed.formatted())×").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("Playback speed")
                }
                control(player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", player.fillsScreen ? "Fit to screen" : "Fill screen", size: 16) { player.fillsScreen.toggle() }
            }
        }
        .padding(.leading, 20).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 2)
        .glass(in: Theme.box(28), tint: Color(hex: 0x1C182A).opacity(0.55))
    }

    var choices: some View {
        HStack(spacing: 24) {
            choice(player.qualityLabel) { open(.quality) }.accessibilityIdentifier("player-quality")
            choice("More") { open(.more) }.accessibilityIdentifier("player-more")
            choice("Audio and subtitles") { open(.tracks) }.accessibilityIdentifier("player-tracks")
            if !player.isLive, player.item?.title.format != "MOVIE" { choice("Episodes") { open(.episodes) }.accessibilityIdentifier("player-episodes") }
            if !player.isOffline, !player.isLive, sources.enabled.count > 1 { choice("Source") { open(.source) } }
        }
    }

    var timeline: some View {
        HStack(spacing: 14) {
            Text(clock(scrub ?? player.position)).font(.footnote.weight(.semibold).monospacedDigit()).fixedSize().accessibilityIdentifier("player-time")
            GeometryReader { proxy in
                let length = max(player.duration, 0.1), shown = player.duration > 0 ? (scrub ?? player.position) / length : 0
                ZStack(alignment: .leading) {
                    Pill().fill(.white.opacity(0.22)).frame(height: scrub == nil ? 6 : 9)
                    Pill().fill(.white.opacity(0.35)).frame(width: proxy.size.width * min(1, player.buffered / length), height: scrub == nil ? 6 : 9)
                    Pill().fill(tint).frame(width: proxy.size.width * min(1, max(0, shown)), height: scrub == nil ? 6 : 9)
                    Circle().fill(.white).frame(width: scrub == nil ? 17 : 22).offset(x: proxy.size.width * min(1, max(0, shown)) - (scrub == nil ? 8.5 : 11))
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    hideTask?.cancel()
                    withAnimation(.spring(duration: 0.2)) { scrub = min(1, max(0, value.location.x / proxy.size.width)) * length }
                }.onEnded { _ in
                    if let scrub { player.seek(to: scrub) }
                    withAnimation(.spring(duration: 0.2)) { scrub = nil }
                    keepControls()
                })
            }
            .frame(height: 34).disabled(player.duration <= 0)
            .accessibilityElement().accessibilityLabel("Position").accessibilityValue("\(clock(player.position)) of \(clock(player.duration))")
            .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
            Text(player.duration > 0 ? clock(max(0, player.duration - (scrub ?? player.position))) + " left" : "").font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.78)).fixedSize().padding(.trailing, 10)
        }
    }

    @ViewBuilder var corner: some View {
        VStack(alignment: .trailing) {
            Spacer()
            if let left = player.nextCountdown {
                HStack(spacing: 14) {
                    Button("Stay") { player.cancelCountdown() }.foregroundStyle(.white.opacity(0.75))
                    Button { player.playNeighbour(1) } label: { Label("Next episode in \(left)", systemImage: "forward.end.fill") }.buttonStyle(MainButtonStyle(tint: tint))
                }
                .font(.headline)
            } else if let skip = player.skip {
                Button { player.skipCurrentRange() } label: { Label(skip.kind.label, systemImage: "forward.fill") }.buttonStyle(MainButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, usesBars ? max(28, bar - 40) : 28).padding(.bottom, showsControls ? (usesBars ? 72 : 130) : 40)
        .animation(.spring(duration: 0.3), value: player.skip).animation(.spring(duration: 0.3), value: player.nextCountdown == nil)
    }

    // MARK: Controls beside the picture

    /// Everything sits in the black bars, so no button covers the video. The
    /// main buttons go on the side without the camera cutout.
    var barControls: some View {
        ZStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.item?.heading ?? "").font(.heading(.subheadline)).lineLimit(1)
                    Text(player.item.map(model.line) ?? "").font(.footnote).foregroundStyle(.white.opacity(0.88)).lineLimit(1).accessibilityIdentifier("player-episode")
                }
                .shadow(color: .black.opacity(0.7), radius: 5)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 30)
                .background { LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom) }
                .allowsHitTesting(false)
                Spacer()
                if !player.isLive {
                    edgeTimeline.background(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 120).allowsHitTesting(false)
                    }
                }
            }
            .padding(.horizontal, bar)
            HStack(spacing: 0) {
                if cutoutOnLeft { sideTools; Spacer(); sideTransport } else { sideTransport; Spacer(); sideTools }
            }
        }
        .ignoresSafeArea()
    }

    var columnWidth: CGFloat { min(bar, 96) }

    var sideTools: some View {
        VStack(spacing: 0) {
            sideControl("xmark", "Close") { player.close() }.accessibilityIdentifier("player-close")
            downloadButton
            Spacer(minLength: 0)
            sideControl("captions.bubble", "Audio and subtitles") { open(.tracks) }.accessibilityIdentifier("player-tracks")
            sideControl("ellipsis", "More") { open(.more) }.accessibilityIdentifier("player-more")
            VStack(spacing: 1) {
                if player.isLive {
                    HStack(spacing: 5) { Circle().fill(Theme.danger).frame(width: 7, height: 7); Text("Live") }.font(.footnote.weight(.bold))
                } else {
                    Text(clock(scrub ?? player.position)).font(.footnote.weight(.bold).monospacedDigit()).accessibilityIdentifier("player-time")
                    Text(player.duration > 0 ? "−" + clock(max(0, player.duration - (scrub ?? player.position))) : " ").font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7).frame(height: 34).padding(.horizontal, 4)
        }
        .padding(.vertical, 14).frame(width: columnWidth)
    }

    var sideTransport: some View {
        VStack(spacing: 0) {
            if !player.isLive {
                if player.item?.title.format != "MOVIE" { sideControl("list.bullet", "Episodes") { open(.episodes) }.accessibilityIdentifier("player-episodes") } else { Color.clear.frame(width: 46, height: 46) }
                Spacer(minLength: 0)
                sideControl("gobackward.\(settings.seekStep)", "Back \(settings.seekStep) seconds", size: 27) { player.seek(by: -Double(settings.seekStep)); keepControls() }
            }
            Spacer(minLength: 0)
            Button { player.togglePlay(); keepControls() } label: {
                Image(systemName: player.phase == .playing ? "pause.fill" : player.phase == .finished ? "arrow.counterclockwise" : "play.fill").font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.onTint).contentTransition(.symbolEffect(.replace)).frame(width: 62, height: 62).background(tint, in: Circle())
            }
            .buttonStyle(PressStyle()).disabled(player.phase.isBusy).opacity(player.phase.isBusy ? 0.5 : 1)
            .accessibilityLabel(player.phase == .playing ? "Pause" : "Play").accessibilityIdentifier("player-toggle")
            Spacer(minLength: 0)
            if !player.isLive {
                sideControl("goforward.\(settings.seekStep)", "Forward \(settings.seekStep) seconds", size: 27) { player.seek(by: Double(settings.seekStep)); keepControls() }
                Spacer(minLength: 0)
                sideControl("forward.end.fill", "Next episode", size: 20) { player.playNeighbour(1) }
            }
        }
        .padding(.vertical, 14).frame(width: columnWidth)
    }

    func sideControl(_ symbol: String, _ label: String, size: CGFloat = 19, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 60, height: 46).contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    /// A thin line low on the picture that thickens under a finger. It stays
    /// clear of the edge, where a swipe belongs to the system.
    var edgeTimeline: some View {
        GeometryReader { proxy in
            let length = max(player.duration, 0.1), shown = player.duration > 0 ? min(1, max(0, (scrub ?? player.position) / length)) : 0
            ZStack(alignment: .bottomLeading) {
                Color.clear
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.5))
                    Rectangle().fill(.white.opacity(0.4)).frame(width: proxy.size.width * min(1, player.buffered / length))
                    Rectangle().fill(tint).frame(width: proxy.size.width * shown)
                }
                .frame(height: scrub == nil ? (Theme.isCinema ? 2 : 6) : 14).clipShape(Pill())
                .overlay(alignment: .leading) { if Theme.isCinema, scrub == nil { Circle().fill(.white).frame(width: 12, height: 12).offset(x: proxy.size.width * shown - 6) } }
                .shadow(color: .black.opacity(0.6), radius: 3).padding(.bottom, scrub == nil ? (Theme.isCinema ? 16 : 14) : 10)
                if let scrub {
                    Text(clock(scrub)).font(.title3.weight(.bold).monospacedDigit()).padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.75), in: Pill())
                        .fixedSize().frame(width: 100).offset(x: min(proxy.size.width - 100, max(0, proxy.size.width * shown - 50)), y: -36)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                hideTask?.cancel()
                withAnimation(.spring(duration: 0.2)) { scrub = min(1, max(0, value.location.x / proxy.size.width)) * length }
            }.onEnded { _ in
                if let scrub { player.seek(to: scrub) }
                withAnimation(.spring(duration: 0.2)) { scrub = nil }
                keepControls()
            })
        }
        .frame(height: 44).disabled(player.duration <= 0).padding(.horizontal, 18).padding(.bottom, 20)
        .accessibilityElement().accessibilityLabel("Position").accessibilityValue("\(clock(player.position)) of \(clock(player.duration))")
        .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
    }

    func findCutout() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let side = scene?.interfaceOrientation, side.isLandscape else { return }
        withAnimation(.easeInOut(duration: 0.2)) { cutoutOnLeft = side == .landscapeRight }
    }

    // MARK: Pieces

    func control(_ symbol: String, _ label: String, size: CGFloat = 18, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 46, height: 46).contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    func choice(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(PressStyle())
    }

    func keepControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            // Interface tests are slower than fingers.
            let seconds: UInt64 = ProcessInfo.processInfo.arguments.contains("-uitest") ? 20 : 4
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, player.phase == .playing, panel == nil, scrub == nil, !UIAccessibility.isVoiceOverRunning else { return }
            showsControls = false
        }
    }

    func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds)), hours = total / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct RoutePicker: UIViewRepresentable {
    let tint: Color
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        view.activeTintColor = UIColor(tint)
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

private struct PlayerPanel: View {
    let kind: PlayerScreen.PanelKind
    let tint: Color
    let close: () -> Void
    let open: (PlayerScreen.PanelKind) -> Void
    let lock: () -> Void
    @State private var showsFile = false
    @State private var offers: [String: PlaybackItem?] = [:]
    @State private var episodes: [SourceEpisode] = []
    @State private var isLoading = false
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(DownloadManager.self) private var downloads
    @Environment(AppModel.self) private var model

    private var name: String {
        switch kind {
        case .quality: return "Quality"
        case .tracks: return "Audio and subtitles"
        case .source: return "Source"
        case .episodes: return "Episodes"
        case .more: return "More"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.heading(.headline)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 44, height: 44).background(.white.opacity(0.11), in: Circle()) }
                    .buttonStyle(PressStyle()).accessibilityLabel("Close options").accessibilityIdentifier("panel-close")
            }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        switch kind {
                        case .quality: quality
                        case .tracks: tracks
                        case .source: source
                        case .episodes: episodeList
                        case .more: more
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: episodes.count) { _, _ in if let ref = player.item?.episode.ref { reader.scrollTo(ref, anchor: .center) } }
            }
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
        .background { Theme.box(32).fill(.ultraThinMaterial).overlay { Theme.box(32).fill(Theme.isRed ? Color.black.opacity(0.86) : Color(hex: 0x14111F).opacity(0.72)) } }
        .overlay { Theme.box(32).stroke(.white.opacity(0.14), lineWidth: 1) }
        .clipShape(Theme.box(32))
        .fileImporter(isPresented: $showsFile, allowedContentTypes: [.item]) { if case .success(let url) = $0 { player.addSubtitle(file: url) } }
        .task { if kind == .episodes { await loadEpisodes() } }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).padding(.top, 14).padding(.bottom, 2)
    }

    private func option(_ name: String, detail: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(isOn ? .bold : .medium)).foregroundStyle(isOn ? Theme.link(tint) : Theme.text).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted) }
                }
                Spacer()
                if isOn { Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.link(tint)) }
            }
            .frame(minHeight: 47).contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
        }
        .buttonStyle(PressStyle()).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var more: some View {
        heading("Enhance picture")
        PillPicker(name: "Enhance picture", options: EnhanceLevel.allCases.map { ($0, $0.label) }, selection: player.enhanceLevel) { player.setEnhance($0) }.padding(.vertical, 6)
        Text(player.enhanceLevel == .strong ? "Redraws lines and adds depth. Uses more battery." : "Sharper, darker lines. Works best below 1080p.").font(.caption).foregroundStyle(Theme.muted).padding(.bottom, 8)
        if player.isEnhancing {
            option("Compare", detail: "Slide to see before and after", isOn: player.comparesPicture) { player.comparesPicture.toggle(); close() }.accessibilityIdentifier("player-compare")
        }
        option("Quality", detail: player.qualityLabel, isOn: false) { open(.quality) }.accessibilityIdentifier("player-quality")
        if !player.isOffline, !player.isLive, sources.enabled.count > 1 { option("Source", detail: player.item?.sourceName, isOn: false) { open(.source) } }
        if !player.isLive {
            heading("Speed")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { speed in
                        Button { player.setSpeed(speed) } label: { Chip(text: speed == 1 ? "Normal" : "\(speed.formatted())×", isOn: settings.playbackSpeed == speed) }.buttonStyle(PressStyle())
                    }
                }
            }
            .scrollIndicators(.hidden).padding(.vertical, 6)
            option("Previous episode", isOn: false) { player.playNeighbour(-1); close() }
        }
        if player.canPictureInPicture { option("Picture in picture", isOn: false) { player.togglePictureInPicture(); close() } }
        HStack {
            Text("AirPlay").font(.subheadline.weight(.medium))
            Spacer()
            RoutePicker(tint: tint).frame(width: 46, height: 46).accessibilityLabel("AirPlay")
        }
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
        option("Fill the screen", detail: "Cuts off a little at the top and bottom", isOn: false) { withAnimation { player.fillsScreen = true }; close() }
        option("Lock controls", isOn: false, action: lock)
    }

    @ViewBuilder private var quality: some View {
        option("Auto", detail: "Adapts to your connection", isOn: player.quality == .auto) { player.setQuality(.auto) }
        ForEach(heights, id: \.self) { height in option(height == 2160 ? "4K" : "\(height)p", isOn: player.quality == .height(height)) { player.setQuality(.height(height)) } }
        if player.candidates.count > 1 {
            heading("Streams")
            ForEach(player.candidates) { candidate in
                option(candidate.label, detail: candidate.url.host, isOn: candidate == player.current) { player.select(candidate) }
            }
        }
    }

    private var heights: [Int] {
        let own = player.variantHeights.isEmpty ? player.candidates.compactMap(\.height) : player.variantHeights
        return Array(Set(own)).sorted(by: >)
    }

    @ViewBuilder private var tracks: some View {
        if let item = player.item, item.episode.hasSub, item.episode.hasDub {
            PillPicker(name: "Version", options: [(.sub, "Subtitled"), (.dub, "Dubbed")], selection: item.audio) { player.setAudioTrack($0); close() }.padding(.bottom, 4)
        }
        if player.audioOptions.count > 1 {
            heading("Audio")
            ForEach(player.audioOptions) { audio in option(audio.name, isOn: player.selectedAudio == audio.id) { player.selectAudio(audio) } }
        }
        heading("Subtitles")
        ForEach(player.subtitleOptions) { choice in option(choice.name, isOn: player.selectedSubtitle == choice) { player.selectSubtitle(choice) } }
        if case .external = player.selectedSubtitle {
            HStack(spacing: 6) {
                Text("Subtitle timing").font(.subheadline.weight(.medium))
                Spacer()
                nudge("minus", "Earlier", -0.5)
                Text("\(player.subtitleDelay.formatted(.number.precision(.fractionLength(1)))) s").font(.subheadline.monospacedDigit()).frame(minWidth: 54)
                nudge("plus", "Later", 0.5)
            }
            .padding(.vertical, 8)
        }
        Button { showsFile = true } label: { Label("Open a subtitle file", systemImage: "folder").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.link(tint)).frame(minHeight: 47) }.buttonStyle(PressStyle())
    }

    private func nudge(_ symbol: String, _ label: String, _ step: Double) -> some View {
        Button { player.subtitleDelay = min(30, max(-30, player.subtitleDelay + step)) } label: { Image(systemName: symbol).font(.subheadline.weight(.bold)).frame(width: 44, height: 44).background(.white.opacity(0.11), in: Circle()) }
            .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    @ViewBuilder private var source: some View {
        ForEach(sources.enabled.filter { !$0.manifest.supportsLive || $0.id == player.item?.moduleId }) { module in
            let isCurrent = module.id == player.item?.moduleId
            let offer = offers[module.id]
            option(module.name, detail: isCurrent ? "Playing now" : offer == nil ? "Checking" : offer! == nil ? "Doesn't have this episode" : "Continues at the same point", isOn: isCurrent) {
                if !isCurrent, let found = offers[module.id] ?? nil {
                    player.switchTo(found)
                    close()
                }
            }
            .disabled(!isCurrent && (offer ?? nil) == nil)
            .task { if !isCurrent, offers[module.id] == nil, let item = player.item { offers[module.id] = .some(await model.locate(item.title, episode: item.episode.number, audio: item.audio, in: module.id)) } }
        }
    }

    @ViewBuilder private var episodeList: some View {
        if isLoading { ProgressView().tint(.white).frame(maxWidth: .infinity).padding(30) }
        ForEach(episodes) { episode in
            episodeOption(episode) {
                guard var next = player.item else { return }
                next.episode = episode
                if !episode.offers(next.audio) { next.audio = episode.hasSub ? .sub : .dub }
                player.playEpisode(next)
                close()
            }
            .id(episode.ref)
            .task { if let title = player.item?.title { await model.guide.load(title, [episode.number]) } }
        }
        if !isLoading, episodes.isEmpty { Text("The episode list isn't available right now.").font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 20) }
    }

    private func episodeOption(_ source: SourceEpisode, action: @escaping () -> Void) -> some View {
        let title = player.item?.title
        let episode = title.map { model.guide.described($0, source) } ?? source
        let name = EpisodeInfo.realName(episode.title), isOn = source.ref == player.item?.episode.ref
        let isFiller = title.map { model.guide.isFiller($0, source.number) } ?? false
        return Button(action: action) {
            HStack(spacing: 12) {
                EpisodePicture(title: title, episode: episode, tint: tint, numberSize: 19).frame(width: 84, height: 48).clipShape(Theme.box(11))
                    .overlay { if isFiller { Theme.box(11).strokeBorder(Theme.filler, lineWidth: 2) } else if isOn { Theme.box(11).stroke(tint, lineWidth: 2) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? "Episode \(episode.label)").font(.subheadline.weight(isOn ? .bold : .medium)).foregroundStyle(isOn ? Theme.link(tint) : Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if isFiller { Tag(text: "Filler", tint: Theme.filler) }
                        if name != nil { Text("Episode \(episode.label)").font(.caption).foregroundStyle(Theme.muted) }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).accessibilityAddTraits(isOn ? .isSelected : [])
        .contextMenu {
            if let item = player.item {
                EpisodeActions(isStarted: false, record: downloads.record(titleKey: item.title.key, episode: source.number, audio: item.audio.rawValue), play: action,
                               download: { model.download(item.title, [source], module: item.moduleId, itemRef: item.itemRef, audio: item.audio); player.show(notice: "Added to downloads") },
                               delete: { downloads.remove($0) })
            }
        }
    }

    private func loadEpisodes() async {
        guard let item = player.item else { return }
        Task { await model.guide.loadKinds(item.title) }
        isLoading = true
        defer { isLoading = false }
        if let found = try? await sources.episodes(item.itemRef, in: item.moduleId), !found.isEmpty {
            episodes = found
        } else {
            // Without a connection, offer what is saved on the device.
            episodes = downloads.finished.filter { $0.titleKey == item.title.key && $0.audio == item.audio.rawValue }
                .sorted { $0.episodeNumber < $1.episodeNumber }.map { model.playbackItem(for: $0, title: item.title).episode }
        }
    }
}

extension PlayerController {
    var qualityLabel: String {
        if let height = currentHeight { return quality == .auto ? "Auto, \(height)p" : "\(height)p" }
        return quality.label
    }
}
