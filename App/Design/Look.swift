import Observation
import SwiftUI

/// The looks the viewer can choose between.
enum Look: String, CaseIterable, Identifiable {
    /// Black, posters that fill the screen, tall lettering and one bright red.
    case premiere
    /// A dark room, cool light, and colour borrowed from the artwork on screen.
    case original
    /// True black, a sharp serif, square corners and one deep red.
    case cinema

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var palette: Palette {
        switch self {
        case .premiere:
            return Palette(ground: Color(hex: 0x070709), raised: Color(hex: 0x17171B), lifted: Color(hex: 0x26262C), line: .white.opacity(0.12), text: Color(hex: 0xF6F6F8),
                           muted: Color(hex: 0xB4B4BD), faint: Color(hex: 0x85858F), accent: Color(hex: 0xEE2738), onTint: .white)
        case .original:
            return Palette(ground: Color(hex: 0x0C0B12), raised: Color(hex: 0x18161F), lifted: Color(hex: 0x24212D), line: .white.opacity(0.09), text: Color(hex: 0xF1EEF6),
                           muted: Color(hex: 0xB3ACC1), faint: Color(hex: 0x7B7489), accent: Color(hex: 0x8CE0D3), onTint: Color(hex: 0x181322))
        case .cinema:
            return Palette(ground: .black, raised: Color(hex: 0x1A1413), lifted: Color(hex: 0x2A2120), line: .white.opacity(0.18), text: Color(hex: 0xF7F1EE),
                           muted: Color(hex: 0xB3A7A3), faint: Color(hex: 0x8F827E), accent: Color(hex: 0xD4202F), onTint: .white)
        }
    }
}

struct Palette {
    let ground, raised, lifted, line, text, muted, faint, accent, onTint: Color
}

/// Holds the look in use, so `Theme` can be read from any view.
@Observable
final class Looks {
    static let shared = Looks()
    var current = Look.premiere
}

/// Small previews to choose from.
struct LookPicker: View {
    @Binding var selection: Look

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Look.allCases) { look in
                let isOn = look == selection
                Button { selection = look } label: {
                    VStack(spacing: 10) {
                        preview(look).overlay { Theme.box(14).strokeBorder(isOn ? Theme.text : .white.opacity(0.14), lineWidth: isOn ? 2 : 1) }
                        HStack(spacing: 6) {
                            if isOn { Image(systemName: "checkmark").font(.caption.weight(.heavy)) }
                            Text(look.label).font(.subheadline.weight(isOn ? .bold : .medium))
                        }
                        .foregroundStyle(isOn ? Theme.text : Theme.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel("\(look.label) theme").accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("look-\(look.rawValue)")
            }
        }
        .padding(.vertical, 14)
    }

    private func preview(_ look: Look) -> some View {
        let palette = look.palette, isCinema = look == .cinema, corner: CGFloat = isCinema ? 2 : look == .premiere ? 6 : 13
        let name: Font = isCinema ? .custom(Font.serif, fixedSize: 24) : look == .premiere ? .poster(27) : .system(size: 17, weight: .heavy).width(.expanded)
        let top: Color = isCinema ? Color(hex: 0x5A1330) : look == .premiere ? Color(hex: 0x8E2A20) : Color(hex: 0x3B3470)
        return VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)
            Text(look == .premiere ? "ANICHILL" : "AniChill").font(name).foregroundStyle(palette.text).lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: corner).fill(look == .premiere ? .white : palette.accent).frame(height: 26)
                    .overlay { Image(systemName: "play.fill").font(.caption2).foregroundStyle(look == .premiere ? .black : palette.onTint) }
                RoundedRectangle(cornerRadius: corner).stroke(.white.opacity(0.35), lineWidth: 1).frame(width: 26, height: 26)
            }
        }
        .padding(12).frame(maxWidth: .infinity).frame(height: 118)
        .background { LinearGradient(colors: [top, palette.ground], startPoint: .top, endPoint: .init(x: 0.5, y: 0.75)) }
        .clipShape(Theme.box(14))
    }
}
