import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

extension PlayerScreen {
    private var isWide: Bool { screen.width > screen.height }
    private var episodeKey: String? { player.item.map { $0.title.key + "|" + $0.episode.ref } }
    /// Until an episode shows its first picture, its title card fills the screen.
    var isOpening: Bool {
        if case .failed = player.phase { return false }
        return player.item != nil && openedEpisode != episodeKey
    }
    private var isUp: Bool { showsControls && !isLocked && panel == nil && !showsStory }

    // MARK: Layers

    @ViewBuilder var premiereLayers: some View {
        if isUp {
            Group {
                Color.black.opacity(scrub == nil ? 0.38 : 0.2)
                LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.34), .init(color: .clear, location: 0.56), .init(color: .black.opacity(0.82), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea().allowsHitTesting(false).opacity(isOpening ? 0 : 1).transition(.opacity)
            premiereTop.frame(maxHeight: .infinity, alignment: .top).padding(.top, isWide ? 12 : 4).padding(.horizontal, isWide ? 4 : 10)
                .opacity(scrub == nil ? 1 : 0).transition(.offset(y: -18).combined(with: .opacity))
            if !isOpening { premiereBottom.frame(maxHeight: .infinity, alignment: .bottom).padding(.horizontal, isWide ? 12 : 18).padding(.bottom, isWide ? 0 : 14)
                .transition(.offset(y: 18).combined(with: .opacity)) }
            if scrub == nil { premiereTransport.transition(.scale(scale: 0.9).combined(with: .opacity)) }
        } else if player.phase.isBusy, !isOpening { SliceLoader(size: 62).allowsHitTesting(false).transition(.opacity) }
        if showsStory { story.transition(.opacity) }
    }

    private var premiereTop: some View {
        let names = VStack(alignment: isWide ? .center : .leading, spacing: 2) {
            Text(player.item?.heading ?? "").font(.system(size: 17, weight: .bold)).lineLimit(1)
            Text(player.item.map(model.line) ?? "").font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).accessibilityIdentifier("player-episode")
        }
        .shadow(color: .black.opacity(0.6), radius: 5).opacity(isOpening ? 0 : 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                control("chevron.left", "Close", size: 21) { player.close() }.accessibilityIdentifier("player-close")
                Spacer(minLength: 0)
                downloadButton
                if player.canPictureInPicture { control("pip.enter", "Picture in picture") { player.togglePictureInPicture() } }
                RoutePicker(tint: Theme.accent).frame(width: 46, height: 46).accessibilityLabel("AirPlay")
                control("ellipsis", "More", size: 20) { open(.more) }.accessibilityIdentifier("player-more")
            }
            .overlay { if isWide { names.padding(.horizontal, 200).allowsHitTesting(false) } }
            if !isWide { names.padding(.horizontal, 14) }
        }
    }

    private var premiereTransport: some View {
        HStack(spacing: isWide ? min(96, screen.width * 0.1) : 38) {
            if !player.isLive { jump(forward: false).opacity(isOpening ? 0 : 1).disabled(isOpening) }
            ZStack {
                if player.phase.isBusy { SliceLoader(size: 62) } else {
                    Button { player.togglePlay(); keepControls() } label: {
                        Image(systemName: player.phase == .playing ? "pause.fill" : player.phase == .finished ? "arrow.counterclockwise" : "play.fill").font(.system(size: 50, weight: .bold))
                            .contentTransition(.symbolEffect(.replace.downUp)).frame(width: 96, height: 96).contentShape(Circle())
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel(player.phase == .playing ? "Pause" : "Play").accessibilityIdentifier("player-toggle")
                }
            }
            .frame(width: 96, height: 96)
            if !player.isLive { jump(forward: true).opacity(isOpening ? 0 : 1).disabled(isOpening) }
        }
        .shadow(color: .black.opacity(0.4), radius: 10).padding(.bottom, isWide ? 14 : 0)
    }

    /// The arrow makes a full turn and the number stays readable in the middle.
    private func jump(forward: Bool) -> some View {
        Button {
            player.seek(by: Double(forward ? settings.seekStep : -settings.seekStep))
            withAnimation(.spring(duration: 0.55, bounce: 0.2)) { turns[forward, default: 0] += forward ? 360 : -360 }
            keepControls()
        } label: {
            ZStack {
                Image(systemName: forward ? "goforward" : "gobackward").font(.system(size: 37, weight: .medium)).rotationEffect(.degrees(turns[forward] ?? 0))
                Text("\(settings.seekStep)").font(.system(size: 12.5, weight: .bold).monospacedDigit()).offset(y: 1.5)
            }
            .frame(width: 70, height: 70).contentShape(Circle())
        }
        .buttonStyle(PressStyle()).accessibilityLabel("\(forward ? "Forward" : "Back") \(settings.seekStep) seconds").sensoryFeedback(.impact(weight: .light), trigger: turns[forward])
    }

    // MARK: Bottom

    private var premiereBottom: some View {
        VStack(spacing: isWide ? 6 : 12) {
            if player.isLive {
                HStack(spacing: 7) { Circle().fill(Theme.accent).frame(width: 8, height: 8); Text("Live").font(.subheadline.weight(.bold)); Spacer() }.frame(height: 34)
            } else { premiereTimeline }
            HStack(spacing: 0) {
                if !player.isLive {
                    Menu {
                        Picker("Speed", selection: Binding { settings.playbackSpeed } set: { player.setSpeed($0) }) {
                            ForEach([2, 1.75, 1.5, 1.25, 1, 0.75, 0.5], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                        }
                    } label: { named("gauge.with.needle", "Speed (\(settings.playbackSpeed.formatted())×)", short: "\(settings.playbackSpeed.formatted())×") }.accessibilityLabel("Playback speed")
                    Spacer(minLength: 0)
                }
                Button { withAnimation(.easeOut(duration: 0.2)) { isLocked = true } } label: { named("lock.open", "Lock", short: "Lock") }.accessibilityLabel("Lock controls")
                Spacer(minLength: 0)
                if !player.isLive, player.item?.title.format != "MOVIE" {
                    Button { open(.episodes) } label: { named("rectangle.stack", "Episodes", short: "Episodes") }.accessibilityIdentifier("player-episodes")
                    Spacer(minLength: 0)
                }
                Button { open(.tracks) } label: { named("captions.bubble", "Audio and subtitles", short: "Subtitles") }.accessibilityIdentifier("player-tracks")
                if following != nil {
                    Spacer(minLength: 0)
                    Button { player.playNeighbour(1) } label: { named("forward.end", "Next episode", short: "Next") }.accessibilityLabel("Next episode")
                }
            }
            .buttonStyle(PressStyle()).opacity(scrub == nil ? 1 : 0)
        }
    }

    private func named(_ symbol: String, _ name: String, short: String) -> some View {
        Group {
            if isWide {
                HStack(spacing: 8) { Image(systemName: symbol).font(.system(size: 16, weight: .semibold)); Text(name).font(.system(size: 14, weight: .semibold)) }
            } else {
                VStack(spacing: 5) { Image(systemName: symbol).font(.system(size: 19, weight: .semibold)); Text(short).font(.system(size: 11, weight: .semibold)) }
            }
        }
        .foregroundStyle(.white).lineLimit(1).fixedSize().frame(minHeight: 42).contentShape(Rectangle())
    }

    private var premiereTimeline: some View {
        let length = max(player.duration, 0.1), now = scrub ?? player.position, isHeld = scrub != nil
        return HStack(spacing: 13) {
            Text(clock(now)).font(.footnote.weight(.semibold).monospacedDigit()).frame(minWidth: 42, alignment: .leading).fixedSize().accessibilityIdentifier("player-time")
            GeometryReader { proxy in
                let width = proxy.size.width, shown = player.duration > 0 ? min(1, max(0, now / length)) : 0, thick: CGFloat = isHeld ? 9 : 4
                ZStack(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.26))
                        Rectangle().fill(.white.opacity(0.28)).frame(width: width * min(1, player.buffered / length))
                        // Where the opening and the ending are.
                        ForEach(player.skips, id: \.self) { range in
                            Rectangle().fill(.white.opacity(0.5)).frame(width: max(3, width * (min(range.end, length) - range.start) / length)).offset(x: width * range.start / length)
                        }
                        Rectangle().fill(Theme.accent).frame(width: width * shown)
                    }
                    .frame(height: thick).clipShape(Capsule())
                    Circle().fill(Theme.accent).frame(width: isHeld ? 24 : 15, height: isHeld ? 24 : 15).shadow(color: .black.opacity(0.4), radius: 3).offset(x: width * shown - (isHeld ? 12 : 7.5))
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if let scrub {
                        VStack(spacing: 1) {
                            Text(clock(scrub)).font(.system(size: 24, weight: .bold).monospacedDigit())
                            if let part = player.skips.first(where: { $0.contains(scrub) }) { Text(part.kind == .outro ? "Ending" : part.kind == .recap ? "Recap" : "Opening").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.75)) }
                        }
                        .shadow(color: .black, radius: 6).fixedSize().frame(width: 120, height: 50, alignment: .bottom).offset(x: min(width - 90, max(-30, width * shown - 60)), y: -46).transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    hideTask?.cancel()
                    let place = min(1, max(0, value.location.x / width)) * length
                    if scrub == nil { withAnimation(.spring(duration: 0.28)) { scrub = place } } else { scrub = place }
                }.onEnded { _ in
                    if let scrub { player.seek(to: scrub) }
                    withAnimation(.spring(duration: 0.28)) { scrub = nil }
                    keepControls()
                })
            }
            .frame(height: 34).disabled(player.duration <= 0).sensoryFeedback(.impact(weight: .light), trigger: isHeld)
            .accessibilityElement().accessibilityLabel("Position").accessibilityValue("\(clock(player.position)) of \(clock(player.duration))")
            .accessibilityAdjustableAction { player.seek(by: $0 == .increment ? 10 : -10) }
            Text(player.duration > 0 ? "−" + clock(max(0, player.duration - now)) : " ").font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.8)).frame(minWidth: 48, alignment: .trailing).fixedSize()
        }
    }

    var premiereUnlock: some View {
        VStack(spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.2)) { isLocked = false }; keepControls() } label: {
                Image(systemName: "lock.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(.black).frame(width: 56, height: 56).background(.white, in: Circle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Unlock")
            Text("Controls are locked. Tap to unlock.").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
        }
        .shadow(color: .black.opacity(0.6), radius: 8).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 26)
    }

    // MARK: Lower right corner

    @ViewBuilder var premiereCorner: some View {
        Group {
            if let left = player.nextCountdown { nextCard(left) } else if let skip = player.skip {
                HStack(spacing: 10) {
                    SkipButton(text: skip.kind.label, done: (player.position - skip.start) / max(1, skip.end - skip.start)) { player.skipCurrentRange() }
                    if skip.kind == .outro, following != nil {
                        Button { player.playNeighbour(1) } label: { Label("Next episode", systemImage: "forward.end.fill") }.buttonStyle(MainButtonStyle())
                    }
                }
                .transition(.offset(x: 30).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, isWide ? 14 : 18).padding(.bottom, isUp ? (isWide ? 98 : 128) : 30)
        .animation(.spring(duration: 0.4, bounce: 0.12), value: player.skip).animation(.spring(duration: 0.4, bounce: 0.12), value: player.nextCountdown == nil)
    }

    private func nextCard(_ left: Int) -> some View {
        let episode = following.map { model.guide.described($0.title, $0.episode) }
        return HStack(spacing: 14) {
            if let episode { EpisodePicture(title: following?.title, episode: episode, tint: Theme.accent).frame(width: 148, height: 84).clipShape(.rect(cornerRadius: 8, style: .continuous)) }
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Up next").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    Text(following.map(model.line) ?? "Next episode").font(.subheadline.weight(.bold)).lineLimit(2).frame(width: 200, alignment: .leading)
                }
                HStack(spacing: 12) {
                    Button { player.playNeighbour(1) } label: {
                        Text("Play in \(left)").contentTransition(.numericText(countsDown: true)).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(.black).frame(width: 104, height: 36)
                            .background(alignment: .leading) { ZStack(alignment: .leading) { Color.white.opacity(0.6); Color.white.frame(width: 104 * CGFloat(7 - left) / 6) } }.clipShape(.rect(cornerRadius: 8, style: .continuous))
                    }
                    .accessibilityLabel("Next episode in \(left)")
                    Button("Stay") { player.cancelCountdown() }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).frame(height: 36)
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(12).background { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial).overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.black.opacity(0.5)) } }
        .animation(.linear(duration: 1), value: left).transition(.offset(x: 60).combined(with: .opacity))
    }

    // MARK: Before and between

    /// The show's own picture and name while the stream is being found.
    var openingCard: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let item = player.item {
                let info = model.guide.info(item.title, item.episode.number)
                Artwork(address: info?.image ?? item.title.banner ?? item.title.poster).id(info?.image ?? "").blur(radius: 14).scaleEffect(1.12).opacity(0.6)
                LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 9) {
                    PosterTitle(name: item.title.name, scale: isWide ? 0.95 : 0.85)
                    Text(model.line(item)).font(.headline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    if case .preparing(let text) = player.phase { Text(text).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.6)).contentTransition(.opacity) }
                }
                .padding(.horizontal, isWide ? 74 : 22).padding(.bottom, isWide ? 46 : 90).frame(maxWidth: 640, alignment: .leading)
            }
        }
        .ignoresSafeArea().allowsHitTesting(false)
    }

    /// Paused for a while: what this is, in case the viewer looked away.
    private var story: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.45)
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
            if let item = player.item {
                let summary = model.guide.info(item.title, item.episode.number)?.summary ?? item.episode.summary ?? item.title.summary
                VStack(alignment: .leading, spacing: 10) {
                    Text("You're watching").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.65))
                    PosterTitle(name: item.title.name, scale: isWide ? 0.9 : 0.8)
                    Text(model.line(item)).font(.headline)
                    if let summary { Text(summary).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineSpacing(2).lineLimit(isWide ? 4 : 7) }
                }
                .frame(maxWidth: 440, alignment: .leading).padding(.horizontal, isWide ? 74 : 24)
                Text("Paused").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, 74).padding(.bottom, 34)
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityElement(children: .combine).accessibilityIdentifier("pause-story")
    }

    func hideStory() {
        storyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.3)) { showsStory = false; showsControls = true }
        if player.phase == .paused { waitForStory() }
    }

    private func waitForStory() {
        storyTask?.cancel()
        storyTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, player.phase == .paused, panel == nil, scrub == nil, !isLocked, !isComparing, !UIAccessibility.isVoiceOverRunning else { return }
            withAnimation(.easeInOut(duration: 0.6)) { showsStory = true }
        }
    }

    func phaseChanged(_ phase: PlayerPhase) {
        if phase == .paused { waitForStory() } else {
            storyTask?.cancel()
            if showsStory { withAnimation(.easeInOut(duration: 0.3)) { showsStory = false } }
        }
        // The title card fades into the first moving picture.
        if phase == .playing || phase == .paused, openedEpisode != episodeKey { withAnimation(.easeInOut(duration: 0.7)) { openedEpisode = episodeKey } }
    }

    func findFollowing(_ item: PlaybackItem) async {
        following = nil
        guard item.title.format != "MOVIE", let next = await player.neighbour?(item, 1), !Task.isCancelled, player.item == item else { return }
        withAnimation { following = next }
        await model.guide.load(next.title, [next.episode.number])
    }

    // MARK: Readouts

    /// Upright, on the side the finger is on.
    func levelMeter(_ kind: SystemLevels.Kind, _ value: Double) -> some View {
        let isVolume = kind == .volume
        return VStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.24))
                Capsule().fill(.white).frame(height: max(5, 150 * value))
            }
            .frame(width: 5, height: 150)
            Image(systemName: isVolume ? (value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.3.fill") : "sun.max.fill", variableValue: value).font(.system(size: 18, weight: .semibold)).frame(width: 30, height: 24)
        }
        .padding(.vertical, 16).padding(.horizontal, 10).background(.black.opacity(0.5), in: .rect(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: .infinity, alignment: isVolume ? .trailing : .leading).padding(.horizontal, 16).allowsHitTesting(false)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(isVolume ? "Volume" : "Brightness") \(Int((value * 100).rounded()))%").accessibilityIdentifier("level-readout")
    }
}

/// Skips a part; the light behind the words shows how much of it is over.
private struct SkipButton: View {
    let text: String
    let done: Double
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { Text(text); Image(systemName: "forward.fill").font(.footnote) }
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 20).frame(height: 48)
                .background {
                    GeometryReader { proxy in
                        Color.black.opacity(0.55)
                        Color.white.opacity(0.22).frame(width: proxy.size.width * min(1, max(0, done))).animation(.linear(duration: 0.3), value: done)
                    }
                }
                .clipShape(.rect(cornerRadius: 10, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1.2) }
        }
        .buttonStyle(PressStyle())
    }
}

/// A double tap sends a curved wave over that side of the picture.
struct SeekRipple: View {
    let forward: Bool
    let seconds: Int
    @State private var isOut = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Ellipse().fill(.white.opacity(isOut ? 0.13 : 0.02)).frame(width: proxy.size.width * 1.5, height: proxy.size.height * 1.7)
                    .scaleEffect(isOut ? 1 : 0.72, anchor: forward ? .trailing : .leading).position(x: forward ? proxy.size.width * 1.02 : -proxy.size.width * 0.02, y: proxy.size.height / 2)
                VStack(spacing: 7) {
                    HStack(spacing: 1) {
                        ForEach(0..<3, id: \.self) { index in
                            Image(systemName: "play.fill").font(.system(size: 17)).rotationEffect(.degrees(forward ? 0 : 180)).opacity(isOut ? 1 : 0.15)
                                .animation(.easeOut(duration: 0.22).delay(Double(forward ? index : 2 - index) * 0.07), value: isOut)
                        }
                    }
                    Text("\(seconds) seconds").font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(.white).position(x: proxy.size.width * (forward ? 0.6 : 0.4), y: proxy.size.height / 2)
            }
        }
        .clipped().allowsHitTesting(false).onAppear { withAnimation(.easeOut(duration: 0.35)) { isOut = true } }
    }
}
