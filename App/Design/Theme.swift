import SwiftUI
import UIKit

/// AniChill's look: a dark room, cool light, and colour borrowed from the
/// artwork on screen.
enum Theme {
    static let ground = Color(hex: 0x0C0B12)
    static let raised = Color(hex: 0x18161F)
    static let lifted = Color(hex: 0x24212D)
    static let line = Color.white.opacity(0.09)
    static let text = Color(hex: 0xF1EEF6)
    static let muted = Color(hex: 0xB3ACC1)
    static let faint = Color(hex: 0x7B7489)
    /// Frost: the one colour that is always AniChill's.
    static let accent = Color(hex: 0x8CE0D3)
    /// Text on light buttons.
    static let ink = Color(hex: 0x181322)
    static let warning = Color(hex: 0xF0B36A)
    static let danger = Color(hex: 0xF2817C)

    static let corner: CGFloat = 16
    static let gutter: CGFloat = 20
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Reads "#rrggbb" taken from a poster and keeps it usable on a dark ground.
    init?(artwork: String?) {
        guard let artwork, artwork.hasPrefix("#"), let value = UInt32(artwork.dropFirst(), radix: 16) else { return nil }
        let color = UIColor(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        self.init(uiColor: UIColor(hue: hue, saturation: min(saturation, 0.42), brightness: max(brightness, 0.93), alpha: 1))
    }
}

extension Font {
    /// Wide, heavy lettering for titles.
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.expanded) }
    static let sectionTitle = Font.system(.title3, weight: .bold).width(.expanded)
}

private struct GroundKey: EnvironmentKey { static let defaultValue = Theme.ground }
extension EnvironmentValues {
    /// The page colour: charcoal, or true black in OLED mode.
    var ground: Color {
        get { self[GroundKey.self] }
        set { self[GroundKey.self] = newValue }
    }
}

struct Page: ViewModifier {
    @Environment(\.ground) private var ground
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(ground.ignoresSafeArea()).foregroundStyle(Theme.text)
    }
}

extension View {
    func page() -> some View { modifier(Page()) }

    /// Real glass on iOS 26 and later, a frosted material before that.
    @ViewBuilder
    func glass(in shape: some Shape = Capsule(), tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.frosted(shape, tint)
        }
        #else
        self.frosted(shape, tint)
        #endif
    }

    private func frosted(_ shape: some Shape, _ tint: Color?) -> some View {
        background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint { shape.fill(tint.opacity(0.35)) }
                shape.stroke(Color.white.opacity(0.12), lineWidth: 0.75)
            }
        }
    }
}

// MARK: Buttons

/// Gentle press feedback for cards and custom buttons.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !still ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

struct MainButtonStyle: ButtonStyle {
    var tint = Color.white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 24).frame(minHeight: 54)
            .background(tint, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 20).frame(minHeight: 54)
            .glass(interactive: true).contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct RoundIconButton: View {
    let symbol: String
    let label: String
    var isOn = false
    var tint = Theme.accent
    var size: CGFloat = 54
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isOn ? tint : Theme.text)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size).glass(in: Circle(), interactive: true).contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct Chip: View {
    let text: String
    var isOn = false
    var symbol: String?
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)) }
            Text(text).font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(isOn ? Theme.ink : Theme.text)
        .padding(.horizontal, 15).frame(minHeight: 38)
        .background(isOn ? AnyShapeStyle(Theme.text) : AnyShapeStyle(Color.white.opacity(0.1)), in: Capsule())
        .contentShape(Capsule())
    }
}

struct Tag: View {
    let text: String
    var tint = Theme.muted
    var body: some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
    }
}

// MARK: States

/// Loading placeholder. Core Animation runs the sweep, so a screen full of
/// these costs the main thread nothing.
struct Shimmer: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var still
    private static let testing = ProcessInfo.processInfo.arguments.contains("-uitest")

    final class Sweep: UIView {
        private let light = CAGradientLayer()
        var moves = true

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor(Theme.raised)
            clipsToBounds = true
            light.colors = [UIColor.clear.cgColor, UIColor.white.withAlphaComponent(0.07).cgColor, UIColor.clear.cgColor]
            light.startPoint = CGPoint(x: 0, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 0.5)
            layer.addSublayer(light)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            light.frame = CGRect(x: -bounds.width, y: 0, width: bounds.width, height: bounds.height)
            restart()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            restart()
        }

        private func restart() {
            light.removeAllAnimations()
            guard moves, window != nil, bounds.width > 0 else { return }
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.toValue = bounds.width * 2
            sweep.duration = 1.4
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false
            light.add(sweep, forKey: "sweep")
        }
    }

    func makeUIView(context: Context) -> Sweep {
        let view = Sweep()
        view.moves = !still && !Self.testing
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: Sweep, context: Context) {}
}

struct Notice: View {
    let symbol: String
    let title: String
    let message: String
    var action: String?
    var perform: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
            Text(title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            Text(message).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            if let action, let perform {
                Button(action, action: perform).buttonStyle(MainButtonStyle(tint: Theme.accent)).padding(.top, 6)
            }
        }
        .frame(maxWidth: 380).padding(30).frame(maxWidth: .infinity)
    }
}

struct InlineProblem: View {
    let message: String
    var retry: (() -> Void)?
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(message).font(.subheadline).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
            if let retry { Button("Retry", action: retry).font(.subheadline.weight(.bold)).tint(Theme.accent) }
        }
        .padding(14).background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.corner))
    }
}

struct ProgressLine: View {
    let value: Double
    var tint = Theme.accent
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(tint).frame(width: max(3, proxy.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 3).accessibilityHidden(true)
    }
}
