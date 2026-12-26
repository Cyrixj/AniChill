import AVFoundation
import Metal
import QuartzCore
import UIKit

/// How much the picture is worked on.
enum EnhanceLevel: String, CaseIterable, Sendable {
    case off, light, strong
    var label: String { rawValue.capitalized }
}

/// The filter itself. Light cleans up compression specks, sharpens the frame at its own size, enlarges it
/// along its edges, then firms up the lines. Strong redraws the lines with two small neural networks
/// trained on anime before that last step.
///
/// The enlarging and sharpening steps follow AMD FidelityFX Super Resolution 1.0,
/// Copyright (c) 2021 Advanced Micro Devices, Inc. The networks are Anime4K's,
/// Copyright (c) 2019-2021 bloc97. Both are used under the MIT License; see THIRD_PARTY.md.
final class PictureFilter {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let convert, clean, sharpen, enlarge, fit, finish: MTLRenderPipelineState
    private var networks: Networks?
    private var cache: CVMetalTextureCache?
    private var plain, tidy, crisp, large, double: MTLTexture?
    private var steps = [MTLTexture?](repeating: nil, count: 8)

    /// Eight steps each: one repairs lines at the frame's size, the other doubles it.
    struct Networks { let restore, upscale: [MTLRenderPipelineState]; let shuffle: MTLRenderPipelineState }
    var hasNetworks: Bool { networks != nil }

    /// Must match `Settings` in the shader source.
    private struct Values {
        var toRed: SIMD4<Float>
        var toGreen: SIMD4<Float>
        var toBlue: SIMD4<Float>
        /// First sharpening, last sharpening, line darkening and its limit.
        var lines: SIMD4<Float>
        var split: Float
        var contrast: Float
        var saturation: Float
        var pad: Float = 0
    }

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        // Built from source at run time, so the build needs no Metal toolchain.
        guard let device, let queue = device.makeCommandQueue(), let library = try? device.makeLibrary(source: Self.common + Self.source, options: nil) else { return nil }
        func pipeline(_ name: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState? { Self.pipeline(library, name, format) }
        guard let convert = pipeline("convert", .rgba8Unorm), let clean = pipeline("clean", .rgba8Unorm), let sharpen = pipeline("sharpen", .rgba8Unorm),
              let enlarge = pipeline("enlarge", .rgba8Unorm), let fit = pipeline("fit", .rgba8Unorm), let finish = pipeline("finish", .bgra8Unorm) else { return nil }
        self.device = device
        self.queue = queue
        (self.convert, self.clean, self.sharpen, self.enlarge, self.fit, self.finish) = (convert, clean, sharpen, enlarge, fit, finish)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        if cache == nil { return nil }
    }

    private static func pipeline(_ library: MTLLibrary, _ name: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState? {
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "corner")
        description.fragmentFunction = library.makeFunction(name: name)
        description.colorAttachments[0].pixelFormat = format
        return try? library.device.makeRenderPipelineState(descriptor: description)
    }

    /// Takes a moment, so it runs in the background; Light fills in until then.
    static func makeNetworks(_ device: MTLDevice) -> Networks? {
        guard let file = Bundle.main.url(forResource: "AnimeNetworks", withExtension: "txt"), let source = try? String(contentsOf: file, encoding: .utf8),
              let library = try? device.makeLibrary(source: common + near + source, options: nil) else { return nil }
        func steps(_ name: String, last: MTLPixelFormat) -> [MTLRenderPipelineState] { (0..<8).compactMap { pipeline(library, "\(name)\($0)", $0 == 7 ? last : .rgba16Float) } }
        let restore = steps("restore", last: .rgba8Unorm), upscale = steps("upscale", last: .rgba16Float)
        guard restore.count == 8, upscale.count == 8, let shuffle = pipeline(library, "shuffle", .rgba8Unorm) else { return nil }
        return Networks(restore: restore, upscale: upscale, shuffle: shuffle)
    }

    func use(_ networks: Networks) { self.networks = networks }

    /// Draws the frame into `target`. Left of `split` (0 to 1) stays untouched.
    func draw(_ frame: CVPixelBuffer, into target: MTLTexture, level: EnhanceLevel = .light, split: Float, buffer: MTLCommandBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        guard let light = texture(frame, 0, .r8Unorm), let color = texture(frame, 1, .rg8Unorm),
              let plain = reuse(&plain, width, height), let tidy = reuse(&tidy, width, height),
              let crisp = reuse(&crisp, width, height), let large = reuse(&large, target.width, target.height),
              let lightTexture = CVMetalTextureGetTexture(light), let colorTexture = CVMetalTextureGetTexture(color) else { return false }
        let networks = level == .strong ? networks : nil
        var values = Self.values(for: frame, split: split, isStrong: networks != nil)
        func pass(_ pipeline: MTLRenderPipelineState, _ inputs: [MTLTexture], _ output: MTLTexture) {
            let description = MTLRenderPassDescriptor()
            description.colorAttachments[0].texture = output
            description.colorAttachments[0].loadAction = .dontCare
            description.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: description) else { return }
            encoder.setRenderPipelineState(pipeline)
            for (index, input) in inputs.enumerated() { encoder.setFragmentTexture(input, index: index) }
            encoder.setFragmentBytes(&values, length: MemoryLayout<Values>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        pass(convert, [lightTexture, colorTexture], plain)
        pass(clean, [plain], tidy)
        if let networks {
            var layers: [MTLTexture] = []
            for index in 0..<8 {
                guard let layer = reuse(&steps[index], width, height, .rgba16Float) else { return false }
                layers.append(layer)
            }
            func run(_ network: [MTLRenderPipelineState], _ input: MTLTexture, _ output: MTLTexture) {
                pass(network[0], [input], layers[0])
                for index in 1..<7 { pass(network[index], [layers[index - 1]], layers[index]) }
                pass(network[7], Array(layers.prefix(7)) + [input], output)
            }
            run(networks.restore, tidy, crisp)
            // Doubling pays off up to 720p. Above that there is little left to enlarge.
            if height <= 800, target.width * 5 > width * 6, let double = reuse(&double, width * 2, height * 2) {
                run(networks.upscale, crisp, layers[7])
                pass(networks.shuffle, [layers[7], crisp], double)
                pass(double.width < large.width ? enlarge : fit, [double], large)
            } else { pass(crisp.width < large.width ? enlarge : fit, [crisp], large) }
        } else {
            pass(sharpen, [tidy], crisp)
            pass(enlarge, [crisp], large)
        }
        pass(finish, [large, plain], target)
        // The frame has to stay alive until the GPU is done with it.
        buffer.addCompletedHandler { _ in _ = (light, color, frame) }
        return true
    }

    private func texture(_ frame: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> CVMetalTexture? {
        guard let cache else { return nil }
        var result: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, frame, nil, format, CVPixelBufferGetWidthOfPlane(frame, plane), CVPixelBufferGetHeightOfPlane(frame, plane), plane, &result)
        return result
    }

    private func reuse(_ slot: inout MTLTexture?, _ width: Int, _ height: Int, _ format: MTLPixelFormat = .rgba8Unorm) -> MTLTexture? {
        if let slot, slot.width == width, slot.height == height { return slot }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .private
        slot = device.makeTexture(descriptor: description)
        return slot
    }

    /// Video-range colour conversion for the frame's own standard.
    private static func values(for frame: CVPixelBuffer, split: Float, isStrong: Bool) -> Values {
        let matrix = CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let isSD = matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) || (matrix == nil && CVPixelBufferGetHeight(frame) < 720)
        let red: Float = isSD ? 0.299 : 0.2126, blue: Float = isSD ? 0.114 : 0.0722, green = 1 - red - blue
        let y: Float = 255 / 219, c: Float = 255 / 224
        let r = 2 * (1 - red) * c, b = 2 * (1 - blue) * c
        let gb = -2 * (1 - blue) * blue / green * c, gr = -2 * (1 - red) * red / green * c
        let black = -16 / 255 * y, middle: Float = 128 / 255
        return Values(toRed: [y, 0, r, black - middle * r], toGreen: [y, gb, gr, black - middle * (gb + gr)], toBlue: [y, b, 0, black - middle * b],
                      lines: isStrong ? [0, 0.9, 0.5, 0.12] : [0.9, 0.9, 0.7, 0.14], split: split, contrast: isStrong ? 0.25 : 0.1, saturation: isStrong ? 1.08 : 1.03)
    }

    private static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct Settings { float4 toRed; float4 toGreen; float4 toBlue; float4 lines; float split; float contrast; float saturation; float pad; };
    struct Point { float4 position [[position]]; float2 uv; };
    constexpr sampler smooth_(filter::linear, address::clamp_to_edge);

    vertex Point corner(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2, id & 2);
        Point out;
        out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
        out.uv = uv;
        return out;
    }

    """

    private static let near = """

    static half4 near(texture2d<half> image, int2 place) {
        int2 last = int2(image.get_width(), image.get_height()) - 1;
        return image.read(uint2(clamp(place, int2(0), last)));
    }

    // Four values per pixel become a two by two block, added to the enlarged picture.
    fragment half4 shuffle(Point in [[stage_in]], texture2d<half> detail [[texture(0)]], texture2d<half> image [[texture(1)]]) {
        int2 p = int2(in.position.xy);
        half4 four = near(detail, p / 2);
        return half4(saturate(image.sample(smooth_, in.uv).rgb + four[(p.y & 1) * 2 + (p.x & 1)]), 1);
    }

    """

    private static let source = """

    static float3 at(texture2d<float> image, int2 place) {
        int2 last = int2(image.get_width(), image.get_height()) - 1;
        return image.read(uint2(clamp(place, int2(0), last))).rgb;
    }

    fragment float4 convert(Point in [[stage_in]], texture2d<float> light [[texture(0)]], texture2d<float> color [[texture(1)]],
                            constant Settings &s [[buffer(0)]]) {
        float4 v = float4(light.sample(smooth_, in.uv).r, color.sample(smooth_, in.uv).rg, 1);
        return float4(saturate(float3(dot(s.toRed, v), dot(s.toGreen, v), dot(s.toBlue, v))), 1);
    }

    // Evens out small differences and leaves real edges alone, so the
    // sharpening after it doesn't bring out compression specks.
    fragment float4 clean(Point in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        int2 p = int2(in.position.xy);
        float3 middle = at(image, p), sum = float3(0); float weight = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            float3 near = at(image, p + int2(x, y)), change = near - middle;
            float w = exp(-float(x * x + y * y) / 4.5 - dot(change, change) / 0.01125);
            sum += near * w; weight += w;
        }
        return float4(sum / weight, 1);
    }

    static float max3(float3 v) { return max(v.r, max(v.g, v.b)); }

    // Sharpens as far as the neighbours allow, so nothing rings or clips, and
    // holds back where the detail looks like compression noise.
    static float3 firm(texture2d<float> image, int2 p, float amount) {
        float3 b = at(image, p + int2(0, -1)), d = at(image, p + int2(-1, 0)), e = at(image, p);
        float3 f = at(image, p + int2(1, 0)), h = at(image, p + int2(0, 1));
        const float3 weight = float3(0.5, 1, 0.5);
        float bl = dot(b, weight), dl = dot(d, weight), el = dot(e, weight), fl = dot(f, weight), hl = dot(h, weight);
        float range = max(max(max(bl, dl), max(fl, hl)), el) - min(min(min(bl, dl), min(fl, hl)), el);
        float noise = 1 - 0.5 * saturate(abs(0.25 * (bl + dl + fl + hl) - el) / max(range, 1e-4));
        float3 low = min(min(b, d), min(f, h)), high = max(max(b, d), max(f, h));
        float3 hitLow = min(low, e) / max(4 * high, 1e-4);
        float3 hitHigh = (1 - max(high, e)) / min(4 * low - 4, -1e-4);
        float lobe = max(-0.1875, min(max3(max(-hitLow, hitHigh)), 0.0)) * amount * noise;
        return saturate((lobe * (b + d + f + h) + e) / (4 * lobe + 1));
    }

    fragment float4 sharpen(Point in [[stage_in]], texture2d<float> image [[texture(0)]], constant Settings &s [[buffer(0)]]) {
        return float4(firm(image, int2(in.position.xy), s.lines.x), 1);
    }

    fragment float4 fit(Point in [[stage_in]], texture2d<float> image [[texture(0)]]) { return image.sample(smooth_, in.uv); }

    static void look(thread float2 &direction, thread float &length, float w, float a, float b, float c, float d, float e) {
        float x = max(abs(d - c), abs(c - b)), dx = d - b;
        float y = max(abs(e - c), abs(c - a)), dy = e - a;
        direction += float2(dx, dy) * w;
        float lx = saturate(abs(dx) / max(x, 1e-5)), ly = saturate(abs(dy) / max(y, 1e-5));
        length += (lx * lx + ly * ly) * w;
    }

    // Enlarges along edges instead of across them.
    fragment float4 enlarge(Point in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        float2 size = float2(image.get_width(), image.get_height());
        float2 place = in.uv * size - 0.5, base = floor(place), pp = place - base;
        int2 p = int2(base);
        const int2 spots[12] = { int2(0,-1), int2(1,-1), int2(-1,0), int2(0,0), int2(1,0), int2(2,0), int2(-1,1), int2(0,1), int2(1,1), int2(2,1), int2(0,2), int2(1,2) };
        float3 c[12]; float l[12];
        for (int i = 0; i < 12; i++) { c[i] = at(image, p + spots[i]); l[i] = dot(c[i], float3(0.5, 1, 0.5)); }
        // 0 b, 1 c, 2 e, 3 f, 4 g, 5 h, 6 i, 7 j, 8 k, 9 l, 10 n, 11 o
        float2 dir = float2(0); float len = 0;
        look(dir, len, (1 - pp.x) * (1 - pp.y), l[0], l[2], l[3], l[4], l[7]);
        look(dir, len, pp.x * (1 - pp.y), l[1], l[3], l[4], l[5], l[8]);
        look(dir, len, (1 - pp.x) * pp.y, l[3], l[6], l[7], l[8], l[10]);
        look(dir, len, pp.x * pp.y, l[4], l[7], l[8], l[9], l[11]);
        float strength = dot(dir, dir);
        dir = strength < 1.0 / 32768.0 ? float2(1, 0) : dir * rsqrt(strength);
        len = len * 0.5; len *= len;
        float stretch = 1 / max(abs(dir.x), abs(dir.y));
        float2 scale = float2(1 + (stretch - 1) * len, 1 - 0.5 * len);
        float lobe = 0.5 + (0.21 - 0.5) * len, clip = 1 / lobe;
        float3 sum = float3(0); float weight = 0;
        for (int i = 0; i < 12; i++) {
            float2 o = float2(spots[i]) - pp;
            float2 v = float2(dot(o, dir), dot(o, float2(-dir.y, dir.x))) * scale;
            float d2 = min(dot(v, v), clip);
            float wb = 0.4 * d2 - 1, wa = lobe * d2 - 1;
            wb = 1.5625 * wb * wb - 0.5625;
            float w = wb * wa * wa;
            sum += c[i] * w; weight += w;
        }
        float3 low = min(min(c[3], c[4]), min(c[7], c[8])), high = max(max(c[3], c[4]), max(c[7], c[8]));
        return float4(clamp(sum / weight, low, high), 1);
    }

    // A last sharpening at full size, darker ink lines, and a little more depth and colour.
    fragment float4 finish(Point in [[stage_in]], texture2d<float> image [[texture(0)]], texture2d<float> original [[texture(1)]],
                           constant Settings &s [[buffer(0)]]) {
        if (s.split > 0) {
            float edge = abs(in.uv.x - s.split) * image.get_width();
            if (edge < 1.5) return float4(1);
            if (in.uv.x < s.split) return float4(original.sample(smooth_, in.uv).rgb, 1);
        }
        float3 color = firm(image, int2(in.position.xy), s.lines.y);
        float2 reach = 1.25 / float2(original.get_width(), original.get_height());
        float3 around = (image.sample(smooth_, in.uv + float2(reach.x, 0)).rgb + image.sample(smooth_, in.uv - float2(reach.x, 0)).rgb
                       + image.sample(smooth_, in.uv + float2(0, reach.y)).rgb + image.sample(smooth_, in.uv - float2(0, reach.y)).rgb) * 0.25;
        const float3 luma = float3(0.2126, 0.7152, 0.0722);
        float ink = min(dot(color, luma) - dot(around, luma) + 0.01, 0.0);
        color = saturate(color + clamp(ink * s.lines.z, -s.lines.w, 0.0));
        color += s.contrast * (color * color * (3 - 2 * color) - color);
        return float4(saturate(mix(float3(dot(color, luma)), color, s.saturation)), 1);
    }
    """
}

/// Shows the enhanced picture on top of the normal one. The normal one keeps
/// playing underneath, so picture in picture and AirPlay carry on unchanged.
@MainActor
final class PictureEnhancer: NSObject {
    enum Trouble { case unsupported, steppedDown, tooSlow, tooHot }

    let layer = CAMetalLayer()
    var onTrouble: ((Trouble) -> Void)?
    var level = EnhanceLevel.light { didSet { if level != oldValue { averageCost = 0; prepare(); redraw() } } }
    /// 0 shows only the enhanced picture; otherwise the share on the left that stays untouched.
    var split: Float = 0 { didSet { redraw() } }
    /// Off while the picture is shown somewhere else.
    var isSuspended = false { didSet { if isSuspended { hide() } else { redraw() } } }
    private(set) var framesDrawn = 0
    private(set) var averageCost: Double = 0

    private var filter: PictureFilter?
    private var output: AVPlayerItemVideoOutput?
    private weak var item: AVPlayerItem?
    private var link: CADisplayLink?
    private var lastFrame: CVPixelBuffer?
    private var inFlight = 0
    private var isPreparing = false
    /// A change came while the GPU was busy; paused video has no next frame to show it.
    private var isStale = false

    override init() {
        super.init()
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.isHidden = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "contents": NSNull()]
    }

    func start(_ item: AVPlayerItem) {
        stop()
        if filter == nil { filter = PictureFilter() }
        guard let filter else { onTrouble?(.unsupported); return }
        layer.device = filter.device
        prepare()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        item.add(output)
        self.output = output
        self.item = item
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Builds the networks once, away from the main thread.
    private func prepare() {
        guard level == .strong, let filter, !filter.hasNetworks, !isPreparing else { return }
        isPreparing = true
        let device = filter.device
        Task.detached(priority: .userInitiated) {
            let networks = PictureFilter.makeNetworks(device)
            await MainActor.run { [weak self] in
                guard let self else { return }
                isPreparing = false
                if let networks { filter.use(networks); averageCost = 0; redraw() } else if output != nil { level = .light; onTrouble?(.steppedDown) }
            }
        }
    }

    /// True once Strong shows its own picture instead of Light's.
    var isAtFullStrength: Bool { level == .strong && filter?.hasNetworks == true }

    func stop() {
        link?.invalidate()
        link = nil
        if let output { item?.remove(output) }
        output = nil
        lastFrame = nil
        framesDrawn = 0
        averageCost = 0
        hide()
    }

    /// Where the picture sits, in the surface's own coordinates.
    func place(_ frame: CGRect, scale: CGFloat) {
        guard frame.width > 1, frame.height > 1 else { return }
        let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        guard layer.frame != frame || layer.drawableSize != size else { return }
        layer.frame = frame
        layer.contentsScale = scale
        layer.drawableSize = size
        redraw()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let output, !isSuspended, UIApplication.shared.applicationState != .background else { return }
        let time = output.itemTime(forHostTime: link.targetTimestamp)
        guard output.hasNewPixelBuffer(forItemTime: time), let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        // HDR has its own tone curve, which this filter would flatten.
        let curve = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        if curve == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) || curve == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            stop()
            onTrouble?(.unsupported)
            return
        }
        lastFrame = frame
        draw(frame)
        if framesDrawn % 240 == 0 { checkLoad() }
    }

    private func redraw() {
        guard let lastFrame, !isSuspended else { return }
        if inFlight < 2 { draw(lastFrame) } else { isStale = true }
    }

    private func draw(_ frame: CVPixelBuffer) {
        guard let filter, inFlight < 2, layer.drawableSize.width > 1, let drawable = layer.nextDrawable(), let buffer = filter.queue.makeCommandBuffer(),
              filter.draw(frame, into: drawable.texture, level: level, split: split, buffer: buffer) else { return }
        inFlight += 1
        buffer.addCompletedHandler { [weak self] done in
            let cost = done.gpuEndTime - done.gpuStartTime
            Task { @MainActor in self?.drew(cost) }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    private func drew(_ cost: Double) {
        inFlight -= 1
        guard output != nil, !isSuspended else { return }
        framesDrawn += 1
        averageCost = averageCost == 0 ? cost : averageCost * 0.95 + cost * 0.05
        layer.isHidden = false
        if isStale { isStale = false; redraw() }
    }

    private func hide() { layer.isHidden = true }

    /// Steps aside before the phone gets hot or the picture starts to stutter.
    private func checkLoad() {
        let isHot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        guard isHot || averageCost > 0.03, !ProcessInfo.processInfo.arguments.contains("-uitest") else { return }
        if level == .strong { level = .light; onTrouble?(.steppedDown); return }
        stop()
        onTrouble?(isHot ? .tooHot : .tooSlow)
    }
}
