import AVFoundation
import SwiftUI
import UIKit

/// The opening, a little over two seconds: a blade cuts the play symbol, the
/// name rises, and the whole screen opens along the same cut.
enum IntroScene {
    static let cut = 0.42, open = 1.55, end = 2.15

    private static func part(_ time: Double, _ from: Double, _ to: Double) -> Double { min(1, max(0, (time - from) / (to - from))) }
    private static func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private static func easeInOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
    private static func smooth(_ x: Double) -> Double { x * x * x * (x * (6 * x - 15) + 10) }
    private static func spring(_ x: Double) -> Double { x <= 0 ? 0 : 1 - exp(-5.2 * x) * cos(13 * x) }

    private struct Spark { let along, across, speed, life: Double }
    private static let sparks: [Spark] = {
        // The same sparks every time, so each opening looks alike.
        var seed: UInt64 = 5
        func next(_ low: Double, _ high: Double) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return low + (high - low) * Double(seed >> 33) / Double(1 << 31)
        }
        return (0..<30).map { _ in Spark(along: next(-1, 1), across: next(-1, 1), speed: next(0.5, 1.1), life: next(0.28, 0.6)) }
    }()

    static func draw(_ context: GraphicsContext, _ size: CGSize, _ time: Double) {
        let radius = min(108, max(64, min(size.width, size.height) * 0.19))
        let center = CGPoint(x: size.width / 2, y: size.height * 0.445)
        let along = Blade.along, across = Blade.across
        let opening = easeInOut(part(time, open, end))
        let clear = size.width / 2 * abs(across.dx) + max(center.y, size.height - center.y) * abs(across.dy) + radius
        let apart = opening * clear, line = Blade.gapCenter(radius)
        let since = max(0, time - cut)
        let lit = part(time, cut, cut + 0.05), flash = exp(-7 * since) * lit
        let appear = easeOut(part(time, 0.04, 0.34))
        let slide = time > cut ? exp(-6 * since) * sin(part(time, cut, cut + 0.05) * .pi / 2) * radius * 0.34 : 0
        let grow = (0.86 + 0.14 * appear) * (1 + 0.05 * easeOut(part(time, cut, open)))
        let on = CGPoint(x: center.x + across.dx * line, y: center.y + across.dy * line)

        for side in [-1.0, 1.0] {
            var half = context
            half.translateBy(x: across.dx * apart * side, y: across.dy * apart * side)
            half.drawLayer { layer in
                let far = 3000.0
                layer.clip(to: Path { path in
                    path.move(to: CGPoint(x: on.x - along.dx * far, y: on.y - along.dy * far))
                    path.addLine(to: CGPoint(x: on.x + along.dx * far, y: on.y + along.dy * far))
                    path.addLine(to: CGPoint(x: on.x + along.dx * far + across.dx * far * side, y: on.y + along.dy * far + across.dy * far * side))
                    path.addLine(to: CGPoint(x: on.x - along.dx * far + across.dx * far * side, y: on.y - along.dy * far + across.dy * far * side))
                    path.closeSubpath()
                })
                let whole = Path(CGRect(x: -far, y: -far, width: far * 2, height: far * 2))
                layer.fill(whole, with: .color(.black))
                let glow = 0.30 * lit * (0.75 + 0.25 * exp(-3 * since))
                layer.fill(whole, with: .radialGradient(Gradient(colors: [Color(red: 0.93, green: 0.15, blue: 0.22, opacity: glow), Color(red: 0.93, green: 0.15, blue: 0.22, opacity: 0)]),
                                                        center: center, startRadius: 0, endRadius: radius * 3.4))
                layer.opacity = appear
                let place = CGPoint(x: center.x - along.dx * slide * side, y: center.y - along.dy * slide * side)
                let strength = 0.3 + 0.7 * lit
                func tone(_ red: Double, _ green: Double, _ blue: Double) -> Color {
                    func mix(_ value: Double) -> Double { value * strength + (1 - value * strength) * flash * 0.9 }
                    return Color(red: mix(red), green: mix(green), blue: mix(blue))
                }
                let size = radius * grow
                Blade.mark(in: layer, center: CGPoint(x: place.x - radius * 0.02, y: place.y), radius: size,
                           fill: .linearGradient(Gradient(colors: [tone(1, 0.42, 0.42), tone(0.93, 0.15, 0.22), tone(0.5, 0.03, 0.08)]),
                                                 startPoint: CGPoint(x: center.x - size * 0.7, y: center.y - size * 0.9), endPoint: CGPoint(x: center.x + size, y: center.y + size * 0.7)),
                           gap: max(0, spring(time - cut - 0.02)), thin: max(0, spring(time - cut - 0.09)))
            }
            // Light runs along both edges while the screen opens.
            if opening > 0, opening < 1 {
                let edge = Path { path in
                    path.move(to: CGPoint(x: on.x - along.dx * 2000, y: on.y - along.dy * 2000))
                    path.addLine(to: CGPoint(x: on.x + along.dx * 2000, y: on.y + along.dy * 2000))
                }
                let fade = pow(1 - opening, 1.2)
                for (width, strength) in [(14.0, 0.10), (6.0, 0.22), (1.6, 0.95)] {
                    half.stroke(edge, with: .color(Color(red: 1, green: 0.55, blue: 0.55, opacity: strength * fade)), lineWidth: width)
                }
            }
        }
        drawName(context, center, radius, time)
        drawSparks(context, on, radius, time)
        drawBlade(context, on, max(size.width, size.height) * 0.72, time)
    }

    private static func drawName(_ context: GraphicsContext, _ center: CGPoint, _ radius: CGFloat, _ time: Double) {
        let fade = 1 - part(time, open - 0.02, open + 0.16)
        guard time > cut, fade > 0 else { return }
        let points = radius * 0.476, gap = radius * 0.066
        let letters = "ANICHILL".map { context.resolve(Text(String($0)).font(.custom(Font.poster, fixedSize: points)).foregroundColor(.white)) }
        let widths = letters.map { $0.measure(in: CGSize(width: 400, height: 400)).width }
        var x = center.x - (widths.reduce(0, +) + gap * CGFloat(letters.count - 1)) / 2
        let top = center.y + radius * 1.3, height = points * 0.98
        for (index, letter) in letters.enumerated() {
            let risen = easeOut(part(time, cut + 0.22 + Double(index) * 0.028, cut + 0.62 + Double(index) * 0.028))
            if risen > 0 {
                var one = context
                one.clip(to: Path(CGRect(x: 0, y: top, width: center.x * 2, height: height)))
                one.opacity = fade * min(1, risen * 1.6)
                one.draw(letter, at: CGPoint(x: x, y: top + height * (1 - risen)), anchor: .topLeading)
            }
            x += widths[index] + gap
        }
    }

    private static func drawSparks(_ context: GraphicsContext, _ on: CGPoint, _ radius: CGFloat, _ time: Double) {
        for spark in sparks {
            let age = (time - cut - 0.02) / spark.life
            guard age > 0, age < 1 else { continue }
            let distance = easeOut(age) * spark.speed * radius * 1.9
            let reach = spark.along * radius * 1.25 + distance * spark.along * 1.4, lift = spark.across * distance * 0.5
            let x = on.x + Blade.along.dx * reach + Blade.across.dx * lift
            let y = on.y + Blade.along.dy * reach + Blade.across.dy * lift + radius * 1.05 * age * age
            let tail = (1 - age) * 19 * spark.speed * (spark.along > 0 ? 1 : -1)
            let trace = Path { path in
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x - Blade.along.dx * tail, y: y - Blade.along.dy * tail))
            }
            context.stroke(trace, with: .color(Color(red: 1, green: 0.78 - 0.4 * age, blue: 0.62 - 0.4 * age, opacity: 1 - age)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    /// A thin lens of light that crosses the screen.
    private static func drawBlade(_ context: GraphicsContext, _ on: CGPoint, _ reach: CGFloat, _ time: Double) {
        let step = part(time, cut - 0.13, cut + 0.11)
        guard step > 0, step < 1 else { return }
        let head = -reach + 2 * reach * smooth(min(1, step * 1.35)), tail = -reach + 2 * reach * smooth(part(step, 0.32, 1))
        let thick = tail * 0.35 + head * 0.65
        func at(_ distance: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: on.x + Blade.along.dx * distance + Blade.across.dx * side, y: on.y + Blade.along.dy * distance + Blade.across.dy * side)
        }
        for (width, color) in [(28.0, Color(red: 1, green: 0.2, blue: 0.25, opacity: 0.12)), (12.0, Color(red: 1, green: 0.35, blue: 0.38, opacity: 0.28)), (4.2, Color(red: 1, green: 0.96, blue: 0.94))] {
            context.fill(Path { path in
                path.move(to: at(tail, 0))
                path.addLine(to: at(thick, width / 2))
                path.addLine(to: at(head, 0))
                path.addLine(to: at(thick, -width / 2))
                path.closeSubpath()
            }, with: .color(color))
        }
    }
}

struct IntroView: View {
    let playsSound: Bool
    /// Whether the page underneath has something to show.
    let isReady: () -> Bool
    /// The screen starts to open.
    let opens: () -> Void
    let done: () -> Void
    @State private var start: Date?
    @State private var isLeaving = false
    @State private var hasOpened = false
    @State private var isSoundReady = false
    @Environment(\.accessibilityReduceMotion) private var still
    @MainActor private static var sound: AVAudioPlayer?

    var body: some View {
        TimelineView(.animation) { line in
            // Holds on the finished mark until it is time to open.
            let elapsed = start.map { line.date.timeIntervalSince($0) } ?? 0
            let time = still ? IntroScene.open - 0.1 : hasOpened ? elapsed : min(elapsed, IntroScene.open)
            Canvas { context, size in IntroScene.draw(context, size, time) }
        }
        .opacity(isLeaving ? 0 : 1)
        .ignoresSafeArea().contentShape(Rectangle()).onTapGesture { skip() }
        .accessibilityElement().accessibilityLabel("AniChill").accessibilityIdentifier("intro")
        .task { await run() }
    }

    private func run() async {
        let hit = UIImpactFeedbackGenerator(style: .rigid), soft = UIImpactFeedbackGenerator(style: .soft)
        hit.prepare()
        // The sound loads beside the interface. If it takes long, the picture starts without it.
        Task { Self.sound = await Self.loadSound(playsSound); isSoundReady = true }
        // Lets the first frame of the app settle, so the motion starts smooth.
        try? await Task.sleep(nanoseconds: 120_000_000)
        for _ in 0..<15 where !isSoundReady { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard !hasOpened else { return }
        if still {
            try? await Task.sleep(nanoseconds: 700_000_000)
            leave()
            return
        }
        start = Date()
        Self.sound?.play()
        try? await Task.sleep(nanoseconds: UInt64(IntroScene.cut * 1_000_000_000))
        guard !hasOpened else { return }
        hit.impactOccurred(intensity: 0.9)
        try? await Task.sleep(nanoseconds: UInt64((IntroScene.open - IntroScene.cut) * 1_000_000_000))
        // On a slow connection the first page gets a moment more, but never long.
        var waited = 0.0
        while !hasOpened, !isReady(), waited < 1.8 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 0.05
        }
        guard !hasOpened else { return }
        soft.impactOccurred(intensity: 0.7)
        await open()
    }

    private func open() async {
        start = Date().addingTimeInterval(-IntroScene.open)
        hasOpened = true
        opens()
        try? await Task.sleep(nanoseconds: UInt64((IntroScene.end - IntroScene.open + 0.03) * 1_000_000_000))
        done()
    }

    /// A tap goes straight to the opening.
    private func skip() {
        guard !hasOpened else { return }
        if still { leave(); return }
        Self.sound?.setVolume(0, fadeDuration: 0.4)
        Task { await open() }
    }

    private func leave() {
        hasOpened = true
        opens()
        withAnimation(.easeInOut(duration: 0.35)) { isLeaving = true } completion: { done() }
    }

    /// Quiet when the phone is on silent, and when something else is playing.
    private static func loadSound(_ isWanted: Bool) async -> AVAudioPlayer? {
        guard isWanted else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Loaded? in
            let session = AVAudioSession.sharedInstance()
            guard !session.isOtherAudioPlaying, let file = Bundle.main.url(forResource: "Intro", withExtension: "m4a") else { return nil }
            try? session.setCategory(.ambient, options: .mixWithOthers)
            guard let player = try? AVAudioPlayer(contentsOf: file) else { return nil }
            player.volume = 0.8
            player.prepareToPlay()
            return Loaded(player: player)
        }.value?.player
    }

    /// Handed over once, before anything plays.
    private struct Loaded: @unchecked Sendable { let player: AVAudioPlayer }
}
