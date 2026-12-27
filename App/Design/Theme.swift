import SwiftUI
import UIKit

/// The colours of the chosen look. Read inside a view, so a change redraws it.
enum Theme {
    static var isCinema: Bool { Looks.shared.current == .cinema }
    static var isPremiere: Bool { Looks.shared.current == .premiere }
    /// The two looks built on black and red.
    static var isRed: Bool { isCinema || isPremiere }
    private static var palette: Palette { Looks.shared.current.palette }

    static var ground: Color { palette.ground }
    static var raised: Color { palette.raised }
    static var lifted: Color { palette.lifted }
    static var line: Color { palette.line }
    static var text: Color { palette.text }
    static var muted: Color { palette.muted }
    static var faint: Color { palette.faint }
    /// The one colour that is always the look's own.
    static var accent: Color { palette.accent }
    /// Text on a button in the accent or in a show's colour.
    static var onTint: Color { palette.onTint }
    /// Text on white.
    static let ink = Color(hex: 0x181322)
    static let warning = Color(hex: 0xF0B36A)
    static let danger = Color(hex: 0xF2817C)
    /// Marks filler episodes, in every look.
    static let filler = Color(hex: 0xFF9A2E)

    /// The accent as small text or a thin icon. Cinema's red needs more light there.
    static var mark: Color { link(accent) }
    static func link(_ tint: Color) -> Color { isRed && tint == accent ? Color(hex: isCinema ? 0xF25A63 : 0xFF5A66) : tint }

    static var corner: CGFloat { isCinema ? 2 : isPremiere ? 8 : 16 }
    static func box(_ radius: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: isCinema ? min(2, radius) : isPremiere ? min(12, radius) : radius) }
    static let gutter: CGFloat = 20

    /// Page titles drawn by iOS follow the look too.
    @MainActor static func styleBars() {
        let font = isCinema ? UIFont(name: Font.serif, size: 38) : nil
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: font ?? (isPremiere ? UIFont.systemFont(ofSize: 31, weight: .bold) : UIFont.systemFont(ofSize: 31, weight: .heavy, width: .expanded))]
        if isCinema, let small = UIFont(name: Font.serif, size: 20) { UINavigationBar.appearance().titleTextAttributes = [.font: small] } else { UINavigationBar.appearance().titleTextAttributes = nil }
    }
}

/// Rounded ends, or a square plate in Cinema. In Premiere tall buttons have
/// small corners and only the low ones are round.
struct Pill: InsettableShape {
    private var inset: CGFloat = 0
    private let isSquare = Theme.isCinema
    private let isSoft = Theme.isPremiere
    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: inset, dy: inset)
        if isSquare { return Path(roundedRect: area, cornerRadius: min(2, area.height / 2)) }
        if isSoft, area.height > 42, area.width > area.height * 1.3 { return Path(roundedRect: area, cornerRadius: 10, style: .continuous) }
        return Capsule().path(in: area)
    }
    func inset(by amount: CGFloat) -> Pill { var copy = self; copy.inset += amount; return copy }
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
    static let serif = "BodoniModa-Display", serifItalic = "BodoniModa-DisplayItalic", poster = "BigShoulders-Black"

    /// Premiere's lettering for names and numbers; meant to be set in capitals.
    static func poster(_ size: CGFloat) -> Font { .custom(poster, fixedSize: size) }

    /// Lettering for the names of shows: wide and heavy, or Cinema's serif.
    static func display(_ size: CGFloat) -> Font {
        if Theme.isPremiere { return poster(size * 1.4) }
        return Theme.isCinema ? .custom(serif, fixedSize: size * 1.18) : .system(size: size, weight: .heavy).width(.expanded)
    }
    static var sectionTitle: Font { Theme.isPremiere ? .system(.title3, weight: .bold) : Theme.isCinema ? .custom(serif, size: 25, relativeTo: .title3) : .system(.title3, weight: .bold).width(.expanded) }
    static func heading(_ style: TextStyle) -> Font {
        if Theme.isPremiere { return .system(style, weight: .bold) }
        guard Theme.isCinema else { return .system(style, weight: .bold).width(.expanded) }
        return .custom(serif, size: style == .headline ? 21 : 19, relativeTo: style)
    }
}

private struct GroundKey: EnvironmentKey { static var defaultValue: Color { Theme.ground } }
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
    func glass(in shape: some Shape = Pill(), tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if Theme.isRed {
            self.plate(shape)
        } else if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.frosted(shape, tint)
        }
        #else
        if Theme.isRed { self.plate(shape) } else { self.frosted(shape, tint) }
        #endif
    }

    /// Cinema has no glass: a dark plate with a hairline.
    private func plate(_ shape: some Shape) -> some View {
        background {
            if Theme.isPremiere { ZStack { shape.fill(.ultraThinMaterial); shape.fill(.black.opacity(0.3)); shape.stroke(.white.opacity(0.13), lineWidth: 0.75) } }
            else { ZStack { shape.fill(.black.opacity(0.6)); shape.stroke(.white.opacity(0.28), lineWidth: 1) } }
        }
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
            .font(.headline).foregroundStyle(tint == .white ? Theme.ink : Theme.onTint).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 24).frame(minHeight: Theme.isPremiere ? 49 : 54)
            .background(tint, in: Pill())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 20).frame(minHeight: 54)
            .glass(interactive: true).contentShape(Pill())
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
                .foregroundStyle(isOn ? Theme.link(tint) : Theme.text)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size).glass(in: Pill(), interactive: true).contentShape(Pill())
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
        .background(isOn ? AnyShapeStyle(Theme.text) : AnyShapeStyle(Color.white.opacity(Theme.isCinema ? 0 : 0.1)), in: Pill())
        .overlay { if Theme.isCinema, !isOn { Pill().stroke(.white.opacity(0.28), lineWidth: 1) } }
        .contentShape(Pill())
    }
}

struct Tag: View {
    let text: String
    var tint = Theme.muted
    var body: some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Theme.box(5))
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
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(Theme.mark)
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
            if let retry { Button("Retry", action: retry).font(.subheadline.weight(.bold)).tint(Theme.mark) }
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
                Pill().fill(.white.opacity(0.22))
                Pill().fill(tint).frame(width: max(3, proxy.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 3).accessibilityHidden(true)
    }
}
