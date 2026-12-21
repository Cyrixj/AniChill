import AVKit
import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI
import UniformTypeIdentifiers

struct PlayerScreen: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var panel: PanelKind?
    @State private var scrub: Double?
    @State private var bounce: (forward: Bool, id: UUID)?
    @State private var isLocked = false

    enum PanelKind: String, Identifiable { case quality, tracks, source; var id: String { rawValue } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(view: player.surface).ignoresSafeArea()
            subtitles
            touchLayer
            if case .failed(let reason) = player.phase { failure(reason) } else {
                if player.phase.isBusy { busy }
                if showsControls, !isLocked { controls.transition(.opacity) }
                if isLocked, showsControls { unlock }
            }
            if !isLocked { corner }
            if let notice = player.notice {
                Text(notice).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10).glass().frame(maxHeight: .infinity, alignment: .top).padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.22), value: showsControls)
        .animation(.easeInOut(duration: 0.25), value: player.notice)
        .statusBarHidden(!showsControls).persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .sheet(item: $panel) { kind in
            PlayerPanel(kind: kind).environment(player).environment(settings).environment(sources).environment(model)
                .presentationDetents([.medium, .large]).presentationBackground(.regularMaterial).preferredColorScheme(.dark).tint(Theme.accent)
        }
        .onAppear {
            if settings.landscapePlayer { AppDelegate.rotate(landscape: true) }
            keepControls()
        }
        .onDisappear { AppDelegate.rotate(landscape: false) }
        .onChange(of: player.phase) { _, phase in if phase == .playing { keepControls() } else { hideTask?.cancel(); showsControls = true } }
        .accessibilityAction(.magicTap) { player.togglePlay() }
    }

    // MARK: Layers

    private var touchLayer: some View {
        HStack(spacing: 0) {
            side(forward: false)
            side(forward: true)
        }
        .ignoresSafeArea()
        .gesture(MagnifyGesture().onEnded { value in withAnimation { player.fillsScreen = value.magnification > 1 } })
    }

    private func side(forward: Bool) -> some View {
        Color.clear.contentShape(Rectangle())
            .overlay {
                if let bounce, bounce.forward == forward {
                    VStack(spacing: 6) {
                        Image(systemName: forward ? "forward.fill" : "backward.fill").font(.title2)
                        Text("\(settings.seekStep) seconds").font(.caption.weight(.bold))
                    }
                    .transition(.opacity)
                }
            }
            .onTapGesture(count: 2) {
                guard !isLocked, !player.isLive else { return }
                player.seek(by: Double(forward ? settings.seekStep : -settings.seekStep))
                let id = UUID()
                withAnimation { bounce = (forward, id) }
                Task {
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    if bounce?.id == id { withAnimation { bounce = nil } }
                }
            }
            .onTapGesture {
                showsControls.toggle()
                if showsControls { keepControls() }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var subtitles: some View {
        if let text = player.subtitleText {
            GeometryReader { proxy in
                Text(text).font(.system(size: max(15, min(proxy.size.width, proxy.size.height * 1.6) * 0.032) * settings.subtitleScale, weight: .semibold))
                    .multilineTextAlignment(.center).shadow(color: .black, radius: 1).shadow(color: .black.opacity(0.9), radius: 4)
                    .padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, showsControls ? 92 : 26)
            }
            .allowsHitTesting(false)
        }
    }

    private var busy: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large).tint(.white)
            if case .preparing(let text) = player.phase { Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.8)) }
        }
        .allowsHitTesting(false)
    }

    private func failure(_ reason: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "play.slash").font(.system(size: 38, weight: .light)).foregroundStyle(Theme.accent)
            Text(reason).font(.headline).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("Try again") { player.retry() }.buttonStyle(MainButtonStyle(tint: Theme.accent))
                if sources.enabled.count > 1 { Button("Other sources") { panel = .source }.buttonStyle(QuietButtonStyle()) }
                Button("Close") { player.close() }.buttonStyle(QuietButtonStyle())
            }
        }
        .padding(24)
    }

    private var unlock: some View {
        Button { isLocked = false; keepControls() } label: { Label("Unlock", systemImage: "lock.open.fill").font(.headline).padding(.horizontal, 18).frame(minHeight: 48).glass(interactive: true) }
            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 30)
    }

    // MARK: Controls

    private var controls: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.62), location: 0), .init(color: .clear, location: 0.32), .init(color: .clear, location: 0.58), .init(color: .black.opacity(0.78), location: 1)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            if !player.phase.isBusy { transport }
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            control("xmark", "Close") { player.close() }.accessibilityIdentifier("player-close")
            VStack(alignment: .leading, spacing: 2) {
                Text(player.item?.heading ?? "").font(.headline).lineLimit(1)
                Text(player.item?.subheading ?? "").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if player.canPictureInPicture { control("pip.enter", "Picture in picture") { player.togglePictureInPicture() } }
            RoutePicker().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
            control("lock", "Lock controls") { isLocked = true }
        }
    }

    private var transport: some View {
        HStack(spacing: 34) {
            control("backward.end.fill", "Previous episode", size: 20) { player.playNeighbour(-1) }.opacity(player.isLive ? 0 : 1)
            if !player.isLive { control("gobackward.\(settings.seekStep)", "Back \(settings.seekStep) seconds", size: 28) { player.seek(by: -Double(settings.seekStep)); keepControls() } }
            Button { player.togglePlay(); keepControls() } label: {
                Image(systemName: player.phase == .playing ? "pause.fill" : player.phase == .finished ? "arrow.counterclockwise" : "play.fill").font(.system(size: 32, weight: .bold))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 78, height: 78).glass(in: Circle(), interactive: true)
            }
            .buttonStyle(PressStyle()).accessibilityLabel(player.phase == .playing ? "Pause" : "Play").accessibilityIdentifier("player-toggle")
            if !player.isLive { control("goforward.\(settings.seekStep)", "Forward \(settings.seekStep) seconds", size: 28) { player.seek(by: Double(settings.seekStep)); keepControls() } }
            control("forward.end.fill", "Next episode", size: 20) { player.playNeighbour(1) }.opacity(player.isLive ? 0 : 1)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if player.isLive {
                HStack(spacing: 7) { Circle().fill(Theme.danger).frame(width: 8, height: 8); Text("Live").font(.subheadline.weight(.bold)); Spacer() }
            } else { timeline }
            HStack(spacing: 20) {
                pill("slider.horizontal.3", qualityLabel) { panel = .quality }.accessibilityIdentifier("player-quality")
                pill("captions.bubble", "Audio & subtitles") { panel = .tracks }.accessibilityIdentifier("player-tracks")
                if !player.isOffline { pill("square.stack.3d.up", player.item?.sourceName ?? "Source") { panel = .source } }
                Spacer()
                if !player.isLive {
                    Menu {
                        Picker("Speed", selection: Binding { settings.playbackSpeed } set: { player.setSpeed($0) }) {
                            ForEach([2, 1.75, 1.5, 1.25, 1, 0.75, 0.5], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                        }
                    } label: { Text("\(settings.playbackSpeed.formatted())×").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 40) }.accessibilityLabel("Playback speed")
                }
                control(player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", player.fillsScreen ? "Fit to screen" : "Fill screen", size: 16) { player.fillsScreen.toggle() }
            }
        }
    }

    private var qualityLabel: String {
        if let height = player.currentHeight { return player.quality == .auto ? "Auto · \(height)p" : "\(height)p" }
        return player.quality.label
    }

    private var timeline: some View {
        HStack(spacing: 14) {
            Text(clock(scrub ?? player.position)).font(.caption.weight(.semibold).monospacedDigit()).frame(width: 58, alignment: .leading).accessibilityIdentifier("player-time")
            GeometryReader { proxy in
                let length = max(player.duration, 0.1), shown = (scrub ?? player.position) / length
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: scrub == nil ? 4 : 8)
                    Capsule().fill(.white.opacity(0.35)).frame(width: proxy.size.width * min(1, player.buffered / length), height: scrub == nil ? 4 : 8)
                    Capsule().fill(Theme.accent).frame(width: proxy.size.width * min(1, max(0, shown)), height: scrub == nil ? 4 : 8)
                    Circle().fill(.white).frame(width: scrub == nil ? 13 : 20).offset(x: proxy.size.width * min(1, max(0, shown)) - (scrub == nil ? 6.5 : 10))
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
            Text("-" + clock(max(0, player.duration - (scrub ?? player.position)))).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.7)).frame(width: 64, alignment: .trailing)
        }
    }

    @ViewBuilder private var corner: some View {
        VStack(alignment: .trailing) {
            Spacer()
            if let left = player.nextCountdown {
                HStack(spacing: 14) {
                    Button("Stay") { player.cancelCountdown() }.foregroundStyle(.white.opacity(0.75))
                    Button { player.playNeighbour(1) } label: { Label("Next episode in \(left)", systemImage: "forward.end.fill") }.buttonStyle(MainButtonStyle())
                }
                .font(.headline)
            } else if let skip = player.skip {
                Button { player.skipCurrentRange() } label: { Label(skip.kind.label, systemImage: "forward.fill") }.buttonStyle(MainButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 28).padding(.bottom, showsControls ? 118 : 34)
        .animation(.spring(duration: 0.3), value: player.skip).animation(.spring(duration: 0.3), value: player.nextCountdown == nil)
    }

    // MARK: Pieces

    private func control(_ symbol: String, _ label: String, size: CGFloat = 18, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 46, height: 46).contentShape(Rectangle()) }
            .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    private func pill(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(label, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).frame(minHeight: 40).contentShape(Rectangle()) }.buttonStyle(PressStyle())
    }

    private func keepControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            // Interface tests are slower than fingers.
            let seconds: UInt64 = ProcessInfo.processInfo.arguments.contains("-uitest") ? 20 : 4
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, player.phase == .playing, panel == nil, !UIAccessibility.isVoiceOverRunning else { return }
            showsControls = false
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds)), hours = total / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        view.activeTintColor = UIColor(Theme.accent)
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

private struct PlayerPanel: View {
    let kind: PlayerScreen.PanelKind
    @State private var showsFile = false
    @State private var offers: [String: PlaybackItem?] = [:]
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch kind {
                case .quality: quality
                case .tracks: tracks
                case .source: source
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(kind == .quality ? "Quality" : kind == .tracks ? "Audio & subtitles" : "Source").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .fileImporter(isPresented: $showsFile, allowedContentTypes: [.item]) { if case .success(let url) = $0 { player.addSubtitle(file: url) } }
    }

    private func option(_ name: String, detail: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text(name).foregroundStyle(Theme.text); if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted) } }
                Spacer()
                if isOn { Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(Theme.accent) }
            }
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private var quality: some View {
        Section {
            option("Auto", detail: "Adapts to your connection", isOn: player.quality == .auto) { player.setQuality(.auto) }
            ForEach(heights, id: \.self) { height in option(height == 2160 ? "4K" : "\(height)p", isOn: player.quality == .height(height)) { player.setQuality(.height(height)) } }
        }
        if player.candidates.count > 1 {
            Section("Streams") {
                ForEach(player.candidates) { candidate in
                    option(candidate.label, detail: candidate.url.host, isOn: candidate == player.current) { player.select(candidate) }
                }
            }
        }
    }

    private var heights: [Int] {
        let own = player.variantHeights.isEmpty ? player.candidates.compactMap(\.height) : player.variantHeights
        return Array(Set(own)).sorted(by: >)
    }

    @ViewBuilder private var tracks: some View {
        if let item = player.item, item.episode.hasSub, item.episode.hasDub {
            Section("Version") { ForEach(AudioTrack.allCases) { track in option(track == .sub ? "Subtitled" : "Dubbed", isOn: item.audio == track) { player.setAudioTrack(track); dismiss() } } }
        }
        if player.audioOptions.count > 1 {
            Section("Audio") { ForEach(player.audioOptions) { audio in option(audio.name, isOn: player.selectedAudio == audio.id) { player.selectAudio(audio) } } }
        }
        Section("Subtitles") {
            ForEach(player.subtitleOptions) { choice in option(choice.name, isOn: player.selectedSubtitle == choice) { player.selectSubtitle(choice) } }
            Button("Open a subtitle file", systemImage: "folder") { showsFile = true }
            if case .external = player.selectedSubtitle {
                Stepper("Timing \(player.subtitleDelay.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) s", value: Binding { player.subtitleDelay } set: { player.subtitleDelay = $0 }, in: -30...30, step: 0.5)
            }
        }
    }

    @ViewBuilder private var source: some View {
        Section {
            ForEach(sources.enabled.filter { !$0.manifest.supportsLive || $0.id == player.item?.moduleId }) { module in
                let isCurrent = module.id == player.item?.moduleId
                let offer = offers[module.id]
                option(module.name, detail: isCurrent ? "Playing now" : offer == nil ? "Checking" : offer! == nil ? "Doesn't have this episode" : "Continues at the same point", isOn: isCurrent) {
                    if !isCurrent, let found = offers[module.id] ?? nil {
                        player.switchTo(found)
                        dismiss()
                    }
                }
                .disabled(!isCurrent && (offer ?? nil) == nil)
                .task { if !isCurrent, offers[module.id] == nil, let item = player.item { offers[module.id] = .some(await model.locate(item.title, episode: item.episode.number, audio: item.audio, in: module.id)) } }
            }
        }
    }
}
