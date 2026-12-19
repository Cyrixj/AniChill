import SwiftUI
import AVKit

@MainActor
struct PlaybackView: View {
    let item: MediaItem
    let playbackURL: URL
    @EnvironmentObject private var state: AppState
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
    @AppStorage("preferredPeakBitRate") private var peakBitRate: Double = 0
    @AppStorage("preferredSubtitles") private var preferSubtitles = false
    private let qualityOptions: [Double] = [0, 1_000_000, 2_500_000, 5_000_000, 10_000_000]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(item.title).font(.headline).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }
            }.padding()
            if let player { VideoPlayer(player: player).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(status, systemImage: failure == nil ? "waveform" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(failure == nil ? Color.secondary : Color.orange)
                    Spacer()
                    if let bitrate { Text(String(format: "%.1f Mb/s", bitrate / 1_000_000)).font(.caption).foregroundStyle(.secondary) }
                }
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.orange)
                    Button("Retry") { attempt += 1 }.buttonStyle(.borderedProminent)
                }
                if duration > 0 {
                    Slider(value: Binding(get: { scrubbing ? scrubPosition : min(position, duration) }, set: { scrubPosition = $0 }), in: 0...duration, onEditingChanged: { editing in
                        if editing { scrubPosition = position; scrubbing = true }
                        else { seek(scrubPosition); scrubbing = false }
                    }).tint(.cyan).accessibilityLabel("Seek video")
                    HStack {
                        Button { seek(position - 10) } label: { Image(systemName: "gobackward.10") }
                        Spacer()
                        Text("\(time(scrubbing ? scrubPosition : position)) / \(time(duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        Button { seek(position + 10) } label: { Image(systemName: "goforward.10") }
                    }.buttonStyle(.bordered)
                    if position / duration >= 0.95, item.episode != nil {
                        Button("Done watching") { save(); dismiss() }.buttonStyle(.borderedProminent)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        if let audio {
                            Menu {
                                ForEach(Array(audio.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        player?.currentItem?.select(option, in: audio); selectedAudio = option.displayName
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
                                    Button("Off") { player?.currentItem?.select(nil, in: subtitles); selectedSubtitle = "Off" }
                                }
                                ForEach(Array(subtitles.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        player?.currentItem?.select(option, in: subtitles); selectedSubtitle = option.displayName
                                    } label: {
                                        if selectedSubtitle == option.displayName { Label(option.displayName, systemImage: "checkmark") }
                                        else { Text(option.displayName) }
                                    }
                                }
                            } label: { Label(selectedSubtitle.isEmpty ? "Subtitles" : selectedSubtitle, systemImage: "captions.bubble") }
                        }
                        if playbackURL.pathExtension.lowercased() == "m3u8" {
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
        }.background(.black)
            .task(id: attempt) { await run() }
            .onDisappear {
                save()
                player?.pause()
                player = nil
            }
    }

    private func seek(_ target: Double) {
        guard target.isFinite, duration > 0 else { return }
        let value = max(0,min(duration,target))
        position = value; player?.seek(to: CMTime(seconds: value, preferredTimescale: 600))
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
        let asset = AVURLAsset(url: playbackURL)
        let media = AVPlayerItem(asset: asset)
        if playbackURL.pathExtension.lowercased() == "m3u8" { media.preferredPeakBitRate = peakBitRate }
        let instance = AVPlayer(playerItem: media)
        instance.defaultRate = speed
        player = instance
        let resume = position > 0 ? position : (item.position ?? 0)
        instance.play()
        var initialized = false
        var ticks = 0
        while !Task.isCancelled && player === instance {
            if media.status == .failed {
                status = "Playback failed"
                let error = media.error as NSError?
                failure = error.map { "\($0.domain) (\($0.code)). Check the source or connection." } ?? "Unable to open this media."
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
                if let a { selectedAudio = media.currentMediaSelection.selectedMediaOption(in: a)?.displayName ?? "" }
                if let s {
                    if preferSubtitles, let option = s.defaultOption ?? s.options.first { media.select(option, in: s) }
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
