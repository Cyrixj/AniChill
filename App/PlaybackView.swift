import SwiftUI
import AVKit
import Combine
import UniformTypeIdentifiers
import AniChillCore

@MainActor
struct PlaybackView: View {
    let item: MediaItem
    let playbackURL: URL
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var packages: InstalledModuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var audio: AVMediaSelectionGroup?
    @State private var subtitles: AVMediaSelectionGroup?
    @State private var status = "Preparing media"
    @State private var failure: String?
    @State private var attempt = 0
    @State private var selectedAudio = ""
    @State private var selectedSubtitle = ""
    @AppStorage("preferredPlaybackSpeed") private var savedSpeed: Double = 1
    @State private var speed: Float = 1
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var bitrate: Double?
    @State private var advancing = false
    @State private var nextFailure: String?
    @State private var nextTask: Task<Void,Never>?
    @State private var ended = false
    @State private var showControls = true
    @State private var replacementURL: URL?
    @State private var triedFallback = false
    @AppStorage("automaticStreamFallback") private var autoFallback = true
    @State private var showSubtitleImport = false
    @State private var externalCues: [SubtitleCue] = []
    @State private var subtitleOffset = 0.0
    @State private var subtitleFile = ""
    private var effectiveURL: URL { replacementURL ?? playbackURL }
    @AppStorage("autoNextEpisode") private var autoNext = true
    @AppStorage("skipSeconds") private var skipSeconds = 10
    @AppStorage("preferredAudioTrack") private var audioName = ""
    @AppStorage("preferredSubtitleTrack") private var subtitleName = ""
    @AppStorage("preferredPeakBitRate") private var peakBitRate: Double = 0
    @AppStorage("preferredSubtitles") private var preferSubtitles = false
    private let qualityOptions: [Double] = [0, 1_000_000, 2_500_000, 5_000_000, 10_000_000]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.headline).lineLimit(2)
                    if let e = item.episode { Text("Episode \(e.number, specifier: "%g") · \(e.key.language.uppercased())").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button { showControls.toggle() } label: { Image(systemName: showControls ? "chevron.down.circle" : "chevron.up.circle") }.accessibilityLabel(showControls ? "Hide player controls" : "Show player controls")
                Button("Done") { dismiss() }
            }.padding()
            if let player {
                VideoPlayer(player: player).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        let caption = SubtitleTrack.text(at: position - subtitleOffset, in: externalCues)
                        if !caption.isEmpty { Text(caption).font(.system(size: 18, weight: .semibold)).multilineTextAlignment(.center).padding(8).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8)).padding(.bottom, 40).allowsHitTesting(false) }
                    }
            }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if showControls || failure != nil || nextFailure != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(status, systemImage: failure == nil ? "waveform" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(failure == nil ? Color.secondary : Color.orange)
                    Spacer()
                    if let bitrate { Text(String(format: "%.1f Mb/s", bitrate / 1_000_000)).font(.caption).foregroundStyle(.secondary) }
                }
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.orange)
                    Button("Retry") { triedFallback = false; attempt += 1 }.buttonStyle(.borderedProminent)
                }
                if duration > 0 {
                    Slider(value: Binding(get: { scrubbing ? scrubPosition : min(position, duration) }, set: { scrubPosition = $0 }), in: 0...duration, onEditingChanged: { editing in
                        if editing { scrubPosition = position; scrubbing = true }
                        else { seek(scrubPosition); scrubbing = false }
                    }).tint(.cyan).accessibilityLabel("Seek video")
                    HStack {
                        Button { seek(position - Double(skipSeconds)) } label: { Label("\(skipSeconds)s", systemImage: "gobackward") }
                        Spacer()
                        Text("\(time(scrubbing ? scrubPosition : position)) / \(time(duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Button { seek(position + Double(skipSeconds)) } label: { Label("\(skipSeconds)s", systemImage: "goforward") }
                    }.buttonStyle(.bordered)
                    if position / duration >= 0.95, item.episode != nil {
                        Button("Done watching") { save(); dismiss() }.buttonStyle(.borderedProminent)
                    }
                }
                if item.episode != nil {
                    HStack {
                        Button { advance() } label: {
                            if advancing { ProgressView() } else { Label("Next episode", systemImage: "forward.end.fill") }
                        }.buttonStyle(.borderedProminent).disabled(advancing)
                        Toggle("Auto-next", isOn: $autoNext).font(.caption).toggleStyle(.switch)
                    }
                    if let nextFailure { Text(nextFailure).font(.caption).foregroundStyle(.orange) }
                }
                HStack {
                    Button { seek(0); player?.play() } label: { Label("Restart", systemImage: "arrow.counterclockwise") }
                        .disabled(duration <= 0 || advancing)
                    Spacer()
                    Button { state.toggleFavorite(item) } label: {
                        Label("Favorite", systemImage: state.media.first(where: { $0.id == item.id })?.favorite == true ? "heart.fill" : "heart")
                    }
                    if state.offlineURL(for: item) == nil && item.url.scheme == "https" {
                        Button { Task { await state.download(item) } } label: { Image(systemName: "arrow.down.circle") }
                            .disabled(state.downloadQueue.contains(item.id) || state.hls.isDownloading(item.id)).accessibilityLabel("Save offline")
                    }
                }.font(.subheadline).buttonStyle(.bordered)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        Menu {
                            Button("Load SRT / VTT file") { showSubtitleImport = true }
                            if !externalCues.isEmpty {
                                Button("Delay +0.5s") { subtitleOffset = min(30, subtitleOffset + 0.5) }
                                Button("Advance −0.5s") { subtitleOffset = max(-30, subtitleOffset - 0.5) }
                                Button("Reset subtitle timing") { subtitleOffset = 0 }
                                Button("Remove external subtitles", role: .destructive) { externalCues = []; subtitleFile = "" }
                            }
                        } label: { Label(subtitleFile.isEmpty ? "External subtitles" : String(format:"Sub offset %+.1fs", subtitleOffset), systemImage: "doc.text") }
                        if let audio {
                            Menu {
                                ForEach(Array(audio.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        player?.currentItem?.select(option, in: audio); selectedAudio = option.displayName; audioName = option.displayName
                                    } label: {
                                        if selectedAudio == option.displayName { Label(option.displayName, systemImage: "checkmark") }
                                        else { Text(option.displayName) }
                                    }
                                }
                            } label: { Label(selectedAudio.isEmpty ? "Audio" : selectedAudio, systemImage: "speaker.wave.2") }
                        }
                        if let subtitles {
                            Menu {
                                if subtitles.allowsEmptySelection {
                                    Button("Off") { player?.currentItem?.select(nil, in: subtitles); selectedSubtitle = "Off"; subtitleName = ""; preferSubtitles = false }
                                }
                                ForEach(Array(subtitles.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        player?.currentItem?.select(option, in: subtitles); selectedSubtitle = option.displayName; subtitleName = option.displayName; preferSubtitles = true
                                    } label: {
                                        if selectedSubtitle == option.displayName { Label(option.displayName, systemImage: "checkmark") }
                                        else { Text(option.displayName) }
                                    }
                                }
                            } label: { Label(selectedSubtitle.isEmpty ? "Subtitles" : selectedSubtitle, systemImage: "captions.bubble") }
                        }
                        if effectiveURL.pathExtension.lowercased() == "m3u8" {
                            Menu {
                                ForEach(qualityOptions, id: \.self) { rate in
                                    Button {
                                        peakBitRate = rate; player?.currentItem?.preferredPeakBitRate = rate
                                    } label: { if rate == peakBitRate { Label(quality(rate), systemImage: "checkmark") } else { Text(quality(rate)) } }
                                }
                            } label: { Label(quality(peakBitRate), systemImage: "slider.horizontal.3") }
                        }
                        Menu {
                            Button(preferSubtitles ? "Disable subtitle preference" : "Prefer available subtitles") {
                                preferSubtitles.toggle()
                                if let group = subtitles {
                                    if preferSubtitles, let option = group.defaultOption ?? group.options.first {
                                        player?.currentItem?.select(option, in: group); selectedSubtitle = option.displayName
                                    } else if group.allowsEmptySelection {
                                        player?.currentItem?.select(nil, in: group); selectedSubtitle = "Off"
                                    }
                                }
                            }
                        } label: { Image(systemName: "captions.bubble.fill") }.accessibilityLabel("Subtitle preference")
                        Menu {
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                Button(String(format: "%gx", rate)) { speed = rate; savedSpeed = Double(rate); player?.defaultRate = rate; if player?.rate != 0 { player?.rate = rate } }
                            }
                        } label: { Label(String(format: "%gx", speed), systemImage: "speedometer") }
                    }.buttonStyle(.bordered)
                }
            }.padding(16)
            }
        }.background(.black)
            .task(id: attempt) { await run() }
            .fileImporter(isPresented: $showSubtitleImport, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, UTType(filenameExtension: "vtt") ?? .plainText, .plainText]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 2 * 1024 * 1024 else { throw ModuleRuntimeError.rejected("Subtitle file exceeds 2 MB.") }
                    let cues = SubtitleTrack.parse(try Data(contentsOf: url))
                    guard !cues.isEmpty else { throw ModuleRuntimeError.rejected("No valid SRT or WebVTT cues found.") }
                    externalCues = cues; subtitleOffset = 0; subtitleFile = url.lastPathComponent
                    if let subtitles, subtitles.allowsEmptySelection { player?.currentItem?.select(nil, in: subtitles); selectedSubtitle = "Off" }
                } catch { nextFailure = error.localizedDescription }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
                guard let finished = note.object as? AVPlayerItem, finished === player?.currentItem, !ended else { return }
                ended = true
                if duration > 0 { position = duration; save() }
                if autoNext && item.episode != nil { advance() }
            }
            .onDisappear {
                nextTask?.cancel()
                save()
                player?.pause()
                player = nil
            }
    }

    private func advance() {
        guard !advancing, item.episode != nil else { return }
        advancing = true; nextFailure = nil
        nextTask = Task { @MainActor in
            defer { advancing = false }
            do {
                guard let next = try await EpisodeContinuation.resolve(after: item, packages: packages) else {
                    nextFailure = "No later episode is available in this language."
                    return
                }
                guard !Task.isCancelled else { return }
                save(); player?.pause()
                try await state.openPreparedMedia(next.request, title: next.title, episode: next.info, quality: next.quality, afterDismissal: true)
                dismiss()
            } catch {
                if !Task.isCancelled { nextFailure = error.localizedDescription }
            }
        }
    }
    private func seek(_ target: Double) {
        guard target.isFinite, duration > 0 else { return }
        let value = max(0,min(duration,target))
        if value < duration - 1 { ended = false }; position = value; player?.seek(to: CMTime(seconds: value, preferredTimescale: 600))
    }
    private func quality(_ rate: Double) -> String { rate == 0 ? "Auto" : String(format: "%g Mb/s cap", rate / 1_000_000) }

    private func time(_ seconds: Double) -> String {
        let n = Int(max(0, min(seconds, 359_999)))
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    private func save() {
        if duration > 0 { state.saveProgress(item.id, position: position, duration: duration) }
    }

    private func run() async {
        player?.pause()
        speed = Float(max(0.5,min(2,savedSpeed)))
        failure = nil; audio = nil; subtitles = nil; selectedAudio = ""; selectedSubtitle = ""
        status = "Preparing media"; bitrate = nil
        let asset = AVURLAsset(url: effectiveURL)
        let media = AVPlayerItem(asset: asset)
        if effectiveURL.pathExtension.lowercased() == "m3u8" { media.preferredPeakBitRate = peakBitRate }
        let instance = AVPlayer(playerItem: media)
        instance.defaultRate = speed
        player = instance
        let resume = position > 0 ? position : (item.position ?? 0)
        instance.play()
        var initialized = false
        var ticks = 0
        var waitingTicks = 0
        while !Task.isCancelled && player === instance {
            // A player can remain waiting indefinitely without reporting .failed.
            if instance.timeControlStatus == .waitingToPlayAtSpecifiedRate && !scrubbing { waitingTicks += 1 }
            else { waitingTicks = 0 }
            let timedOut = waitingTicks >= 50 && !effectiveURL.isFileURL
            if media.status == .failed || timedOut {
                if autoFallback && !triedFallback && item.episode != nil && !effectiveURL.isFileURL {
                    triedFallback = true; status = "Finding approved alternative…"
                    instance.pause()
                    do {
                        if let alternative = try await EpisodeContinuation.resolve(after: item, packages: packages, retrySame: true, excludeURL: effectiveURL), !Task.isCancelled {
                            replacementURL = try await state.prepareReplacement(item.id, request: alternative.request, quality: alternative.quality)
                            attempt += 1
                            return
                        }
                    } catch { if Task.isCancelled { return } }
                }
                status = "Playback failed"
                let error = media.error as NSError?
                failure = timedOut ? "The stream stopped responding. Retry or choose another approved stream." : (error.map { "\($0.domain) (\($0.code)). Check the source or connection." } ?? "Unable to open this media.")
                instance.pause()
                return
            }
            if media.status == .readyToPlay && !initialized {
                initialized = true
                let length = media.duration.seconds
                if length.isFinite && length > 0 && resume > 2 && resume < length * 0.95 {
                    await instance.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
                }
                let a = try? await asset.loadMediaSelectionGroup(for: .audible)
                let s = try? await asset.loadMediaSelectionGroup(for: .legible)
                guard !Task.isCancelled, player === instance else { return }
                audio = a; subtitles = s
                if let a {
                    if let option = a.options.first(where: { $0.displayName == audioName }) { media.select(option, in: a) }
                    selectedAudio = media.currentMediaSelection.selectedMediaOption(in: a)?.displayName ?? ""
                }
                if let s {
                    if externalCues.isEmpty && preferSubtitles, let option = s.options.first(where: { $0.displayName == subtitleName }) ?? s.defaultOption ?? s.options.first { media.select(option, in: s) }
                    else if (!preferSubtitles || !externalCues.isEmpty) && s.allowsEmptySelection { media.select(nil, in: s) }
                    selectedSubtitle = media.currentMediaSelection.selectedMediaOption(in: s)?.displayName ?? "Off"
                }
            }
            switch instance.timeControlStatus {
            case .playing: status = "Playing"
            case .paused: status = media.status == .readyToPlay ? "Paused" : "Preparing media"
            case .waitingToPlayAtSpecifiedRate: status = "Buffering"
            @unknown default: status = "Preparing media"
            }
            let elapsed = instance.currentTime().seconds
            let length = media.duration.seconds
            if elapsed.isFinite && elapsed >= 0 { position = elapsed }
            if length.isFinite && length > 0 { duration = length }
            if let rate = media.accessLog()?.events.last?.observedBitrate, rate > 0 { bitrate = rate }
            ticks += 1
            if ticks % 10 == 0 { save() }
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
        }
    }
}
