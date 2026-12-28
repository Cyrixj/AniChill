import CoreImage
import LibraryCore
import SwiftUI

/// The colour each poster lends to the screens that show it.
@MainActor @Observable
final class PosterColors {
    static let shared = PosterColors()
    private var found: [String: String] = [:]

    /// The show's colour, or AniChill's own until the poster has been read.
    func tint(_ poster: String?) -> Color { Theme.isRed ? Theme.accent : Color(artwork: poster.flatMap { found[$0] }) ?? Theme.accent }

    /// The poster's own colour in every look, or nil until it has been read.
    func own(_ poster: String?) -> Color? { Color(artwork: poster.flatMap { found[$0] }) }

    func learn(_ poster: String?) async {
        guard let poster, found[poster] == nil, let url = URL(string: poster), let color = await ImageLoader.shared.accent(url) else { return }
        withAnimation(.easeInOut(duration: 0.5)) { found[poster] = color }
    }
}

/// A dim, blurred copy of the poster behind a whole page. The blur is made
/// once, on a tiny image, so scrolling over it costs nothing.
struct Ambient: View {
    let poster: String?
    /// How dark the wash is, and where on the page it has gone.
    var dim = 0.58
    var reach = 0.92
    /// The last one is the picture of now. Those under it stay until it has faded in, so the page never dips to black.
    @State private var layers: [Layer] = []
    @Environment(\.ground) private var ground
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Layer: Identifiable {
        let id = UUID()
        let address: String
        let image: UIImage
    }

    var body: some View {
        ZStack {
            ground
            if !layers.isEmpty, !Theme.isCinema {
                ForEach(layers) { layer in
                    Color.clear
                        .overlay { Image(uiImage: layer.image).resizable().interpolation(.high).scaledToFill() }
                        .clipped().transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
                LinearGradient(stops: [.init(color: .black.opacity(dim), location: 0), .init(color: .black.opacity(dim + 0.02), location: reach * 0.43), .init(color: ground, location: reach)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        .task(id: poster) {
            guard let poster, layers.last?.address != poster, let url = URL(string: poster), let image = await ImageLoader.shared.ambient(url), !Task.isCancelled else { return }
            withAnimation(still ? nil : .easeInOut(duration: 0.55)) { layers.append(Layer(address: poster, image: image)) }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, layers.count > 1 else { return }
            layers.removeFirst(layers.count - 1)
        }
    }
}

/// Keeps the clock readable while content scrolls under it.
struct StatusShade: View {
    @Environment(\.ground) private var ground
    var body: some View {
        GeometryReader { proxy in
            LinearGradient(stops: [.init(color: ground.opacity(0.9), location: 0), .init(color: ground.opacity(0.6), location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: proxy.safeAreaInsets.top + 14).ignoresSafeArea()
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Two or three choices in one glass capsule.
struct PillPicker<Value: Hashable>: View {
    let name: String
    let options: [(value: Value, label: String)]
    let selection: Value
    var height: CGFloat = 46
    let choose: (Value) -> Void
    @Namespace private var marker

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button { withAnimation(.spring(duration: 0.3)) { choose(option.value) } } label: {
                    Text(option.label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(isOn ? Theme.ink : Theme.muted).padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { if isOn { Pill().fill(Theme.text).matchedGeometryEffect(id: "on", in: marker) } }
                        .contentShape(Pill())
                }
                .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3).frame(height: height).background(.white.opacity(0.1), in: Pill())
        .overlay { Pill().stroke(.white.opacity(0.12), lineWidth: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}
