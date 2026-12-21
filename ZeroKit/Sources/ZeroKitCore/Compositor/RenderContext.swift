import CoreGraphics
import Foundation
import Metal
import simd

// MARK: - GPU Structs (16-byte aligned, matched 1:1 with ZeroKitShaders.swift)

public struct BlurUniformsGPU {
    public var texelSize: SIMD2<Float>
    public var maxUV: SIMD2<Float>
    public var offset: Float
    public var pad0: Float = 0
    public var pad1: Float = 0
    public var pad2: Float = 0

    public init(texelSize: SIMD2<Float>, maxUV: SIMD2<Float>, offset: Float) {
        self.texelSize = texelSize
        self.maxUV = maxUV
        self.offset = offset
    }
}

public struct BlitUniformsGPU {
    public var uvScale: SIMD2<Float>
    public var pad: SIMD2<Float> = .zero

    public init(uvScale: SIMD2<Float>) {
        self.uvScale = uvScale
    }
}

public struct UIFrameUniformsGPU {
    public var resolution: SIMD2<Float>
    public var uvScale: SIMD2<Float>

    public init(resolution: SIMD2<Float>, uvScale: SIMD2<Float>) {
        self.resolution = resolution
        self.uvScale = uvScale
    }
}

public struct ScrollEdgePocketUniformsGPU {
    public var resolution: SIMD2<Float>
    public var uvScale: SIMD2<Float>
    public var boundsX: SIMD2<Float>
    public var cutoffPt: Float
    public var maskSigmaPt: Float
    public var backingScale: Float
    public var intensity: Float
    public var isLightMode: Float
    public var pad0: Float = 0
    public var tintColor: SIMD4<Float>

    public init(
        resolution: SIMD2<Float>,
        uvScale: SIMD2<Float>,
        boundsX: SIMD2<Float>,
        cutoffPt: Float,
        maskSigmaPt: Float,
        backingScale: Float,
        intensity: Float,
        isLightMode: Float,
        tintColor: SIMD4<Float>
    ) {
        self.resolution = resolution
        self.uvScale = uvScale
        self.boundsX = boundsX
        self.cutoffPt = cutoffPt
        self.maskSigmaPt = maskSigmaPt
        self.backingScale = backingScale
        self.intensity = intensity
        self.isLightMode = isLightMode
        self.tintColor = tintColor
    }
}

/// Configuration for the iOS 26-style soft top scroll-edge blur rendered in Metal.
public struct ScrollEdgePocketConfig: Sendable {
    public let barHeightPt: Float
    public let pocketExtentPt: Float
    public let leadingInsetPt: Float
    public let trailingInsetPt: Float
    public let intensity: Float
    public let maskSigmaPt: Float
    public let tintColor: SIMD4<Float>

    public init(
        barHeightPt: Float = 62,
        pocketExtentPt: Float = 116,
        leadingInsetPt: Float = 0,
        trailingInsetPt: Float = 0,
        intensity: Float = 1.0,
        maskSigmaPt: Float = 20.0,
        tintColor: SIMD4<Float>
    ) {
        self.barHeightPt = barHeightPt
        self.pocketExtentPt = pocketExtentPt
        self.leadingInsetPt = leadingInsetPt
        self.trailingInsetPt = trailingInsetPt
        self.intensity = max(0, min(1, intensity))
        self.maskSigmaPt = maskSigmaPt
        self.tintColor = tintColor
    }
}

public struct CardInstanceGPU {
    public var rect: SIMD4<Float>
    public var clipRect: SIMD4<Float>
    public var uvRect: SIMD4<Float>
    public var borderColor: SIMD4<Float>
    public var tintColor: SIMD4<Float>
    public var params0: SIMD4<Float>
    public var params1: SIMD4<Float>
    public var params2: SIMD4<Float>
    public var params3: SIMD4<Float>
    public var params4: SIMD4<Float>

    public init(
        rect: SIMD4<Float>,
        clipRect: SIMD4<Float>,
        uvRect: SIMD4<Float>,
        borderColor: SIMD4<Float>,
        tintColor: SIMD4<Float>,
        params0: SIMD4<Float>,
        params1: SIMD4<Float>,
        params2: SIMD4<Float>,
        params3: SIMD4<Float>,
        params4: SIMD4<Float>
    ) {
        self.rect = rect
        self.clipRect = clipRect
        self.uvRect = uvRect
        self.borderColor = borderColor
        self.tintColor = tintColor
        self.params0 = params0
        self.params1 = params1
        self.params2 = params2
        self.params3 = params3
        self.params4 = params4
    }
}

public struct UIInstanceGPU {
    public var rect: SIMD4<Float>
    public var clipRect: SIMD4<Float>
    public var fillColor: SIMD4<Float>
    public var fillColorBottom: SIMD4<Float>
    public var borderColor: SIMD4<Float>
    public var params0: SIMD4<Float>
    public var params1: SIMD4<Float>
    public var params2: SIMD4<Float>
    public var params3: SIMD4<Float>
    public var params4: SIMD4<Float>

    public init(
        rect: SIMD4<Float>,
        clipRect: SIMD4<Float>,
        fillColor: SIMD4<Float>,
        fillColorBottom: SIMD4<Float> = SIMD4<Float>(0, 0, 0, -1),
        borderColor: SIMD4<Float> = .zero,
        params0: SIMD4<Float>,
        params1: SIMD4<Float>,
        params2: SIMD4<Float> = .zero,
        params3: SIMD4<Float> = .zero,
        params4: SIMD4<Float> = .zero
    ) {
        self.rect = rect
        self.clipRect = clipRect
        self.fillColor = fillColor
        self.fillColorBottom = fillColorBottom
        self.borderColor = borderColor
        self.params0 = params0
        self.params1 = params1
        self.params2 = params2
        self.params3 = params3
        self.params4 = params4
    }
}

/// Liquid Glass foreground vibrancy:
/// - `.none`: standard `sourceOver` alpha compositing.
/// - `.plusLighter`: dark-mode glass vibrancy (`clamp(dst + rgb * cov, 0, 1)`), `+0.95` primary / `+0.30` secondary.
/// - `.plusDarker`: light-mode glass vibrancy (`clamp(dst - rgb * cov, 0, 1)`), `-1.00` primary / `-0.40` secondary.
public enum GlyphVibrancy: UInt8, Sendable {
    case none = 0
    case plusLighter = 1
    case plusDarker = 2

    public static func glassPrimary(isLightMode: Bool) -> (color: SIMD4<Float>, vibrancy: GlyphVibrancy) {
        if isLightMode {
            return (SIMD4<Float>(1.0, 1.0, 1.0, 1.0), .plusDarker)
        } else {
            return (SIMD4<Float>(0.95, 0.95, 0.95, 1.0), .plusLighter)
        }
    }

    public static func glassSecondary(isLightMode: Bool) -> (color: SIMD4<Float>, vibrancy: GlyphVibrancy) {
        if isLightMode {
            return (SIMD4<Float>(0.40, 0.40, 0.40, 1.0), .plusDarker)
        } else {
            return (SIMD4<Float>(0.30, 0.30, 0.30, 1.0), .plusLighter)
        }
    }
}

public struct GlyphInstanceGPU {
    public var rect: SIMD4<Float>       // x, y, w, h in px
    public var uvRect: SIMD4<Float>     // u0, v0, u1, v1
    public var color: SIMD4<Float>      // straight RGBA
    public var clipRect: SIMD4<Float>   // x, y, w, h in px
    public var flags: SIMD4<Float>      // x: isColorGlyph, y: isR8Mono, z: vibrancyMode

    public init(rect: SIMD4<Float>, uvRect: SIMD4<Float>, color: SIMD4<Float>, clipRect: SIMD4<Float>, isColorGlyph: Float, isR8Mono: Float, vibrancyMode: Float = 0) {
        self.rect = rect
        self.uvRect = uvRect
        self.color = color
        self.clipRect = clipRect
        self.flags = SIMD4<Float>(isColorGlyph, isR8Mono, vibrancyMode, 0)
    }
}

// MARK: - OKLab Perceptual Palette

public struct ZeroKitPalette: Sendable {
    public let isLight: Bool
    public let light: Float
    public let canvasBg: SIMD4<Float>
    public let surface: SIMD4<Float>
    public let surfaceElevated: SIMD4<Float>
    public let surfaceSubtle: SIMD4<Float>
    public let border: SIMD4<Float>
    public let borderStrong: SIMD4<Float>
    public let textPrimary: SIMD4<Float>
    public let textSecondary: SIMD4<Float>
    public let textMuted: SIMD4<Float>
    public let accent: SIMD4<Float>
    public let accentSoft: SIMD4<Float>
    public let good: SIMD4<Float>
    public let warn: SIMD4<Float>
    public let danger: SIMD4<Float>
    public let glassTint: SIMD4<Float>
    public let glassBorder: SIMD4<Float>

    public static func resolved(
        isLight: Bool,
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false
    ) -> ZeroKitPalette {
        let borderBoost: Float = increaseContrast ? 2.1 : 1.0
        let mutedBoost: Float = increaseContrast ? 1.15 : 1.0
        if isLight {
            return ZeroKitPalette(
                isLight: true,
                light: 1.0,
                canvasBg: SIMD4<Float>(0.961, 0.961, 0.969, 1.0),
                surface: SIMD4<Float>(1.0, 1.0, 1.0, 1.0),
                surfaceElevated: SIMD4<Float>(1.0, 1.0, 1.0, 1.0),
                surfaceSubtle: SIMD4<Float>(0.0, 0.0, 0.0, increaseContrast ? 0.09 : 0.05),
                border: SIMD4<Float>(0.0, 0.0, 0.0, min(0.55, 0.10 * borderBoost)),
                borderStrong: SIMD4<Float>(0.0, 0.0, 0.0, min(0.75, 0.16 * borderBoost)),
                textPrimary: SIMD4<Float>(0.0, 0.0, 0.0, increaseContrast ? 1.0 : 0.88),
                textSecondary: SIMD4<Float>(0.0, 0.0, 0.0, min(1.0, 0.56 * mutedBoost)),
                textMuted: SIMD4<Float>(0.0, 0.0, 0.0, min(1.0, 0.38 * mutedBoost)),
                accent: SIMD4<Float>(0.0, 0.478, 1.0, 1.0),
                accentSoft: SIMD4<Float>(0.0, 0.478, 1.0, increaseContrast ? 0.20 : 0.12),
                good: SIMD4<Float>(0.141, 0.541, 0.239, 1.0),
                warn: SIMD4<Float>(0.788, 0.416, 0.0, 1.0),
                danger: SIMD4<Float>(0.843, 0.0, 0.082, 1.0),
                glassTint: reduceTransparency ? SIMD4<Float>(0.98, 0.98, 0.985, 0.97) : SIMD4<Float>(1.0, 1.0, 1.0, 0.06),
                glassBorder: SIMD4<Float>(increaseContrast ? 0.15 : 1.0, increaseContrast ? 0.15 : 1.0, increaseContrast ? 0.16 : 1.0, 0.50)
            )
        } else {
            return ZeroKitPalette(
                isLight: false,
                light: 0.0,
                canvasBg: SIMD4<Float>(0.118, 0.118, 0.122, 1.0),
                surface: SIMD4<Float>(0.149, 0.149, 0.157, 1.0),
                surfaceElevated: SIMD4<Float>(0.184, 0.184, 0.192, 1.0),
                surfaceSubtle: SIMD4<Float>(1.0, 1.0, 1.0, increaseContrast ? 0.11 : 0.06),
                border: SIMD4<Float>(1.0, 1.0, 1.0, min(0.50, 0.10 * borderBoost)),
                borderStrong: SIMD4<Float>(1.0, 1.0, 1.0, min(0.70, 0.16 * borderBoost)),
                textPrimary: SIMD4<Float>(1.0, 1.0, 1.0, increaseContrast ? 1.0 : 0.90),
                textSecondary: SIMD4<Float>(1.0, 1.0, 1.0, min(1.0, 0.62 * mutedBoost)),
                textMuted: SIMD4<Float>(1.0, 1.0, 1.0, min(1.0, 0.42 * mutedBoost)),
                accent: SIMD4<Float>(0.039, 0.518, 1.0, 1.0),
                accentSoft: SIMD4<Float>(0.039, 0.518, 1.0, increaseContrast ? 0.24 : 0.15),
                good: SIMD4<Float>(0.188, 0.820, 0.345, 1.0),
                warn: SIMD4<Float>(1.0, 0.624, 0.039, 1.0),
                danger: SIMD4<Float>(1.0, 0.271, 0.227, 1.0),
                glassTint: reduceTransparency ? SIMD4<Float>(0.15, 0.15, 0.16, 0.97) : SIMD4<Float>(0.14, 0.14, 0.15, 0.10),
                glassBorder: SIMD4<Float>(1.0, 1.0, 1.0, min(0.65, 0.18 * borderBoost))
            )
        }
    }

    /// Perceptual OKLab lightness shift (Björn Ottosson OKLab) for crisp hover/pressed states.
    public static func shiftOKLabLightness(_ rgba: SIMD4<Float>, deltaL: Float) -> SIMD4<Float> {
        func toLinear(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
        }
        func toSRGB(_ c: Float) -> Float {
            let cl = max(0, min(1, c))
            return cl <= 0.0031308 ? cl * 12.92 : 1.055 * powf(cl, 1.0 / 2.4) - 0.055
        }
        let r = toLinear(rgba.x), g = toLinear(rgba.y), b = toLinear(rgba.z)
        let l = cbrtf(max(0, 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b))
        let m = cbrtf(max(0, 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b))
        let s = cbrtf(max(0, 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b))

        var L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bk = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        L = max(0.0, min(1.0, L + deltaL))

        let l2 = L + 0.3963377774 * a + 0.2158037573 * bk
        let m2 = L - 0.1055613458 * a - 0.0638541728 * bk
        let s2 = L - 0.0894841775 * a - 1.2914855480 * bk
        let l3 = l2 * l2 * l2, m3 = m2 * m2 * m2, s3 = s2 * s2 * s2
        let outR = toSRGB(+4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3)
        let outG = toSRGB(-1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3)
        let outB = toSRGB(-0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)
        return SIMD4<Float>(outR, outG, outB, rgba.w)
    }
}

// MARK: - Render Layers, Hit Regions, Scroll Zones & Semantic AX

/// Strict painter-order Z-layers. Layers 0..2 render into `sceneTex` before the blur pass;
/// layers 3..5 render after it so Liquid Glass refracts everything beneath it.
public enum RenderLayer: Int, CaseIterable, Sendable {
    case baseChrome = 0
    case cards = 1
    case cardOverlays = 2
    case glassChrome = 3
    case promotedCard = 4
    case overlay = 5
}

public enum AXRole: String, Codable, Sendable {
    case button
    case toggle
    case tab
    case slider
    case popUpButton
    case menu
    case menuItem
    case progressIndicator
    case link
    case image
    case table
    case cell
    case textField
    case textArea
    case searchField
    case card
    case scrollArea
    case list
    case row
    case group
    case heading
    case staticText
}

public struct HitRegion: Sendable {
    public let id: String
    public let rectPt: CGRect
    public let clipRectPt: CGRect?
    public let zOrder: Int
    public let role: AXRole
    public let label: String
    public let value: String?
    public let groupID: String?
    public let isSelected: Bool
    public let isEnabled: Bool
    public let isInteractive: Bool

    public init(
        id: String,
        rectPt: CGRect,
        clipRectPt: CGRect? = nil,
        zOrder: Int = 0,
        role: AXRole = .button,
        label: String = "",
        value: String? = nil,
        groupID: String? = nil,
        isSelected: Bool = false,
        isEnabled: Bool = true,
        isInteractive: Bool = true
    ) {
        self.id = id
        self.rectPt = rectPt
        self.clipRectPt = clipRectPt
        self.zOrder = zOrder
        self.role = role
        self.label = label
        self.value = value
        self.groupID = groupID
        self.isSelected = isSelected
        self.isEnabled = isEnabled
        self.isInteractive = isInteractive
    }
}

public struct ScrollZone: Sendable {
    public let id: String
    public let rectPt: CGRect
    public let isHorizontal: Bool

    public init(id: String, rectPt: CGRect, isHorizontal: Bool) {
        self.id = id
        self.rectPt = rectPt
        self.isHorizontal = isHorizontal
    }
}

public struct CardDrawCommand {
    public let instance: CardInstanceGPU
    public let rgbaTexture: MTLTexture?

    public init(instance: CardInstanceGPU, rgbaTexture: MTLTexture? = nil) {
        self.instance = instance
        self.rgbaTexture = rgbaTexture
    }
}

public struct ScrollbarGeometry: Sendable {
    public let id: String
    public let trackRectPt: CGRect
    public let thumbRectPt: CGRect
    public let hitRectPt: CGRect
    public let maxOffset: Float
    public let isHorizontal: Bool

    public init(id: String, trackRectPt: CGRect, thumbRectPt: CGRect, hitRectPt: CGRect, maxOffset: Float, isHorizontal: Bool) {
        self.id = id
        self.trackRectPt = trackRectPt
        self.thumbRectPt = thumbRectPt
        self.hitRectPt = hitRectPt
        self.maxOffset = maxOffset
        self.isHorizontal = isHorizontal
    }
}

// MARK: - Immutable RenderScene

public struct RenderScene {
    public let viewportPt: CGSize
    public let scale: Float
    public let isLightMode: Bool
    public let clearColor: SIMD4<Float>
    public private(set) var layerUI: [[UIInstanceGPU]]
    public private(set) var layerCards: [[CardDrawCommand]]
    public private(set) var layerGlyphs: [[[GlyphInstanceGPU]]]
    public private(set) var layerVibrantLighterGlyphs: [[[GlyphInstanceGPU]]]
    public private(set) var layerVibrantDarkerGlyphs: [[[GlyphInstanceGPU]]]
    public let cachedTotalUIInstances: Int
    public let cachedTotalCards: Int
    public let cachedTotalGlyphQuads: Int
    public let glassBandsPx: [SIMD4<Float>]
    public let scrollEdgePocket: ScrollEdgePocketConfig?
    public let hitRegions: [HitRegion]
    public let scrollZones: [ScrollZone]
    public let scrollbars: [String: ScrollbarGeometry]
    public let isAnimating: Bool

    public var needsBlurPyramid: Bool { !glassBandsPx.isEmpty }

    public var totalUIInstances: Int { cachedTotalUIInstances }
    public var totalCards: Int { cachedTotalCards }
    public var totalGlyphQuads: Int { cachedTotalGlyphQuads }

    /// Releases transient GPU instance arrays once `Compositor.encode` has copied them to Metal ring
    /// buffers, keeping `RenderContext`'s backing arrays uniquely referenced (refcount == 1) so the
    /// next frame's `beginFrame()` avoids 120 Hz Swift copy-on-write reallocations (~1.3 MB/frame).
    public mutating func releaseGeometryStorage() {
        layerUI = []
        layerCards = []
        layerGlyphs = []
        layerVibrantLighterGlyphs = []
        layerVibrantDarkerGlyphs = []
    }

    public func hitTest(pointPt: CGPoint, includeNonInteractive: Bool = false) -> HitRegion? {
        var best: HitRegion?
        for region in hitRegions {
            guard region.isEnabled else { continue }
            if !includeNonInteractive && !region.isInteractive { continue }
            if let clip = region.clipRectPt, !clip.contains(pointPt) { continue }
            guard region.rectPt.contains(pointPt) else { continue }
            if best == nil || region.zOrder >= best!.zOrder {
                best = region
            }
        }
        return best
    }

    public func horizontalScrollZone(at pointPt: CGPoint) -> ScrollZone? {
        scrollZones.last { $0.isHorizontal && $0.rectPt.contains(pointPt) }
    }
}

// MARK: - Immediate-Mode Per-Frame RenderContext

public final class RenderContext {
    public let atlas: GlyphAtlas
    public private(set) var viewportPt: CGSize = .zero
    public private(set) var scale: Float = 2.0
    public private(set) var isLightMode: Bool = false
    public private(set) var reduceTransparency: Bool = false
    public private(set) var increaseContrast: Bool = false
    public private(set) var palette: ZeroKitPalette = .resolved(isLight: false)
    /// Seconds since the canvas started, as passed to `beginFrame`.
    public private(set) var time: Float = 0

    public var clearColor = SIMD4<Float>(0.048, 0.052, 0.064, 1.0)
    public var isAnimating: Bool = false

    /// Shifts everything drawn sideways and clips it to `pagePt`, so one canvas can draw two pages mid-swipe.
    public private(set) var pagePt: CGRect?
    public private(set) var shiftPt: CGFloat = 0
    private var shiftPx: Float = 0
    private var dropsHits = false

    /// `hits: false` draws a page that can't be touched or read by VoiceOver, such as one sliding in.
    public func page(_ rect: CGRect?, shift: CGFloat, hits: Bool = true) {
        pagePt = rect
        dropsHits = !hits
        shiftPx = (Float(shift) * scale).rounded()
        shiftPt = CGFloat(shiftPx / scale)
    }

    private var layerUI: [[UIInstanceGPU]] = Array(repeating: [], count: RenderLayer.allCases.count)
    private var layerCards: [[CardDrawCommand]] = Array(repeating: [], count: RenderLayer.allCases.count)
    private var layerGlyphs: [[[GlyphInstanceGPU]]] = Array(repeating: [], count: RenderLayer.allCases.count)
    private var layerVibrantLighterGlyphs: [[[GlyphInstanceGPU]]] = Array(repeating: [], count: RenderLayer.allCases.count)
    private var layerVibrantDarkerGlyphs: [[[GlyphInstanceGPU]]] = Array(repeating: [], count: RenderLayer.allCases.count)
    private var rawGlassRectsPx: [SIMD4<Float>] = []
    private var scrollEdgePocket: ScrollEdgePocketConfig?
    public private(set) var hitRegions: [HitRegion] = []
    private var scrollZones: [ScrollZone] = []
    private var scrollbars: [String: ScrollbarGeometry] = [:]

    /// Configures an iOS 26-style soft top scroll-edge blur veil that dissolves
    /// scrolled content cleanly behind floating Liquid Glass bars.
    public func setScrollEdgePocket(
        barHeightPt: Float = 62,
        pocketExtentPt: Float = 116,
        leadingInsetPt: Float = 0,
        trailingInsetPt: Float = 0,
        intensity: Float,
        maskSigmaPt: Float = 20.0,
        tintColor: SIMD4<Float>? = nil
    ) {
        let clamped = max(0, min(1, intensity))
        guard clamped > 0.002 else { return }
        let defaultTint = isLightMode
            ? SIMD4<Float>(0.955, 0.960, 0.972, 0.44)
            : SIMD4<Float>(0.048, 0.052, 0.064, 0.50)
        if reduceTransparency {
            // Respect Reduce Transparency with a crisp opaque gradient-free header scrim
            let bandW = max(1, Float(viewportPt.width) - leadingInsetPt - trailingInsetPt)
            addRect(
                CGRect(x: CGFloat(leadingInsetPt), y: 0, width: CGFloat(bandW), height: CGFloat(barHeightPt)),
                fill: SIMD4<Float>(palette.canvasBg.x, palette.canvasBg.y, palette.canvasBg.z, 0.96 * clamped),
                layer: .glassChrome
            )
            return
        }
        scrollEdgePocket = ScrollEdgePocketConfig(
            barHeightPt: barHeightPt,
            pocketExtentPt: pocketExtentPt,
            leadingInsetPt: leadingInsetPt,
            trailingInsetPt: trailingInsetPt,
            intensity: clamped,
            maskSigmaPt: maskSigmaPt,
            tintColor: tintColor ?? defaultTint
        )
        // Ensure the 6-mip blur pyramid covers the top scroll pocket band
        let minXPx = leadingInsetPt * scale
        let maxXPx = max(minXPx + 2, (Float(viewportPt.width) - trailingInsetPt) * scale)
        rawGlassRectsPx.append(SIMD4<Float>(minXPx, 0, maxXPx - minXPx, pocketExtentPt * scale))
    }

    public init(atlas: GlyphAtlas) {
        self.atlas = atlas
    }

    public func beginFrame(
        viewportPt: CGSize,
        scale: Float,
        isLightMode: Bool,
        time: Float = 0,
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false
    ) {
        self.viewportPt = viewportPt
        self.scale = max(1.0, scale)
        self.isLightMode = isLightMode
        self.time = time
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.palette = ZeroKitPalette.resolved(
            isLight: isLightMode,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )

        for i in 0..<layerUI.count {
            layerUI[i].removeAll(keepingCapacity: true)
            layerCards[i].removeAll(keepingCapacity: true)
            for p in 0..<layerGlyphs[i].count {
                layerGlyphs[i][p].removeAll(keepingCapacity: true)
            }
            for p in 0..<layerVibrantLighterGlyphs[i].count {
                layerVibrantLighterGlyphs[i][p].removeAll(keepingCapacity: true)
            }
            for p in 0..<layerVibrantDarkerGlyphs[i].count {
                layerVibrantDarkerGlyphs[i][p].removeAll(keepingCapacity: true)
            }
        }
        rawGlassRectsPx.removeAll(keepingCapacity: true)
        scrollEdgePocket = nil
        hitRegions.removeAll(keepingCapacity: true)
        scrollZones.removeAll(keepingCapacity: true)
        scrollbars.removeAll(keepingCapacity: true)

        clearColor = palette.canvasBg
        isAnimating = false
        page(nil, shift: 0)
    }

    public func finishScene() -> RenderScene {
        let pxW = max(1.0, Float(viewportPt.width) * scale)
        let pxH = max(1.0, Float(viewportPt.height) * scale)
        let bands = Self.mergedGlassBands(rawGlassRectsPx, viewportPx: SIMD2<Float>(pxW, pxH), maxBands: 6)
        let sumPages: ([[[GlyphInstanceGPU]]]) -> Int = { layers in
            layers.reduce(0) { acc, pages in acc + pages.reduce(0) { $0 + $1.count } }
        }
        let totalUI = layerUI.reduce(0) { $0 + $1.count }
        let totalCardCount = layerCards.reduce(0) { $0 + $1.count }
        let totalGlyphs = sumPages(layerGlyphs) + sumPages(layerVibrantLighterGlyphs) + sumPages(layerVibrantDarkerGlyphs)
        return RenderScene(
            viewportPt: viewportPt,
            scale: scale,
            isLightMode: isLightMode,
            clearColor: clearColor,
            layerUI: layerUI,
            layerCards: layerCards,
            layerGlyphs: layerGlyphs,
            layerVibrantLighterGlyphs: layerVibrantLighterGlyphs,
            layerVibrantDarkerGlyphs: layerVibrantDarkerGlyphs,
            cachedTotalUIInstances: totalUI,
            cachedTotalCards: totalCardCount,
            cachedTotalGlyphQuads: totalGlyphs,
            glassBandsPx: bands,
            scrollEdgePocket: scrollEdgePocket,
            hitRegions: hitRegions,
            scrollZones: scrollZones,
            scrollbars: scrollbars,
            isAnimating: isAnimating
        )
    }

    // MARK: - Registration Helpers

    public func registerHit(_ region: HitRegion) {
        guard !dropsHits else { return }
        guard let page = pagePt else { return hitRegions.append(region) }
        let rect = region.rectPt.offsetBy(dx: shiftPt, dy: 0)
        guard rect.intersects(page) else { return }
        hitRegions.append(HitRegion(id: region.id, rectPt: rect, clipRectPt: region.clipRectPt.map { $0.offsetBy(dx: shiftPt, dy: 0).intersection(page) } ?? page,
                                    zOrder: region.zOrder, role: region.role, label: region.label, value: region.value, groupID: region.groupID,
                                    isSelected: region.isSelected, isEnabled: region.isEnabled, isInteractive: region.isInteractive))
    }

    public func registerScrollbar(_ geom: ScrollbarGeometry) {
        scrollbars[geom.id] = geom
    }

    public func registerScrollZone(id: String, rectPt: CGRect, isHorizontal: Bool = false) {
        scrollZones.append(ScrollZone(id: id, rectPt: rectPt, isHorizontal: isHorizontal))
    }

    @inline(__always)
    public func toPx(_ r: CGRect) -> SIMD4<Float> {
        SIMD4<Float>(
            Float(r.origin.x) * scale + shiftPx,
            Float(r.origin.y) * scale,
            Float(r.size.width) * scale,
            Float(r.size.height) * scale
        )
    }

    @inline(__always)
    public func toClipPx(_ clipPt: CGRect?) -> SIMD4<Float> {
        guard var c = clipPt ?? pagePt.map({ $0.offsetBy(dx: -shiftPt, dy: 0) }) else { return .zero }
        if let page = pagePt { c = c.intersection(page.offsetBy(dx: -shiftPt, dy: 0)) }
        // CRITICAL: A non-nil empty/null clip rect (e.g. from `cardRect.intersection(viewport)` when scrolled offscreen)
        // MUST reject all fragments rather than collapsing to `.zero` (which the shader treats as unclipped!).
        if c.isNull || c.isEmpty || c.width <= 0 || c.height <= 0 {
            return SIMD4<Float>(-1_000_000, -1_000_000, 1, 1)
        }
        return toPx(c)
    }

    // MARK: - Primitives: Solid, Gradient, Liquid Glass, Analytical Shadow

    /// Temporarily overrides `increaseContrast` & `reduceTransparency` (and resolved `palette`) for a scoped sub-pass.
    public func withAccessibilityOverrides(increaseContrast: Bool, reduceTransparency: Bool, _ body: () -> Void) {
        let prevC = self.increaseContrast
        let prevT = self.reduceTransparency
        let prevP = self.palette
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
        self.palette = ZeroKitPalette.resolved(
            isLight: isLightMode,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )
        defer {
            self.increaseContrast = prevC
            self.reduceTransparency = prevT
            self.palette = prevP
        }
        body()
    }

    public func addRect(
        _ rectPt: CGRect,
        radiusPt: Float = 0,
        fill: SIMD4<Float>,
        fillBottom: SIMD4<Float>? = nil,
        gradientAxis: Float = 0,
        border: SIMD4<Float> = .zero,
        borderWidthPt: Float = 0,
        opacity: Float = 1.0,
        continuous: Bool = false,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .baseChrome
    ) {
        guard rectPt.width > 0.1, rectPt.height > 0.1, opacity > 0.002 else { return }
        let inst = UIInstanceGPU(
            rect: toPx(rectPt),
            clipRect: toClipPx(clipPt),
            fillColor: fill,
            fillColorBottom: fillBottom ?? SIMD4<Float>(0, 0, 0, -1),
            borderColor: border,
            params0: SIMD4<Float>(radiusPt * scale, borderWidthPt * scale, 0.0, opacity),
            params1: SIMD4<Float>(isLightMode ? 1.0 : 0.0, gradientAxis, time, scale),
            params2: SIMD4<Float>(continuous ? 1.0 : 0.0, 0, 0, 0)
        )
        layerUI[layer.rawValue].append(inst)
    }

    /// Emits a clear refractive Liquid Glass control lens (the lifted thumb of a pressed switch or slider).
    /// Respects `reduceTransparency` by falling back cleanly to a crisp opaque elevated capsule.
    public func addClearGlassLens(
        _ rectPt: CGRect,
        radiusPt: Float,
        tint: SIMD4<Float> = .zero,
        strength: Float = 1.0,
        opacity: Float = 1.0,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .glassChrome
    ) {
        guard rectPt.width > 0.5, rectPt.height > 0.5, opacity > 0.002 else { return }
        if reduceTransparency {
            let opaqueFill = isLightMode
                ? SIMD4<Float>(1.0, 1.0, 1.0, 0.96)
                : SIMD4<Float>(0.22, 0.22, 0.24, 0.96)
            let borderCol = isLightMode
                ? SIMD4<Float>(0.0, 0.0, 0.0, 0.35)
                : SIMD4<Float>(1.0, 1.0, 1.0, 0.45)
            addRect(rectPt, radiusPt: radiusPt, fill: opaqueFill, border: borderCol, borderWidthPt: 1.0, opacity: opacity, continuous: true, clipPt: clipPt, layer: layer)
            return
        }
        let rectPx = toPx(rectPt)
        rawGlassRectsPx.append(rectPx)
        let inst = UIInstanceGPU(
            rect: rectPx,
            clipRect: toClipPx(clipPt),
            fillColor: tint,
            borderColor: .zero,
            params0: SIMD4<Float>(radiusPt * scale, 0, 7.0, opacity),
            params1: SIMD4<Float>(isLightMode ? 1.0 : 0.0, strength, time, scale),
            params2: SIMD4<Float>(increaseContrast ? 1.0 : 0.0, 0, 0, 0)
        )
        layerUI[layer.rawValue].append(inst)
    }

    public func addLiquidGlass(
        _ rectPt: CGRect,
        radiusPt: Float,
        tint: SIMD4<Float>? = nil,
        border: SIMD4<Float>? = nil,
        borderWidthPt: Float = 0.5,
        strength: Float = 1.0,
        opacity: Float = 1.0,
        isNested: Bool = false,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .glassChrome
    ) {
        guard rectPt.width > 0.5, rectPt.height > 0.5, opacity > 0.002 else { return }
        if reduceTransparency {
            // System Reduce Transparency accessibility preference: crisp opaque surface + clear border
            addRect(
                rectPt,
                radiusPt: radiusPt,
                fill: palette.surfaceElevated,
                border: border ?? palette.borderStrong,
                borderWidthPt: max(1.0, borderWidthPt),
                opacity: opacity,
                clipPt: clipPt,
                layer: layer
            )
            return
        }
        let rectPx = toPx(rectPt)
        rawGlassRectsPx.append(rectPx)
        let inst = UIInstanceGPU(
            rect: rectPx,
            clipRect: toClipPx(clipPt),
            fillColor: tint ?? SIMD4<Float>(0, 0, 0, 0),
            fillColorBottom: SIMD4<Float>(0, 0, 0, -1),
            borderColor: border ?? palette.glassBorder,
            params0: SIMD4<Float>(radiusPt * scale, borderWidthPt * scale, 1.0, opacity),
            params1: SIMD4<Float>(isLightMode ? 1.0 : 0.0, strength, time, scale),
            params2: SIMD4<Float>(isNested ? 1.0 : 0.0, 0, 0, 0)
        )
        layerUI[layer.rawValue].append(inst)
    }

    public func addSoftShadow(
        _ rectPt: CGRect,
        radiusPt: Float,
        sigmaPt: Float,
        offsetYPt: Float = 6,
        color: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0.28),
        opacity: Float = 1.0,
        occluderOpaque: Bool = false,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .baseChrome
    ) {
        guard rectPt.width > 0.5, rectPt.height > 0.5, opacity > 0.002 else { return }
        let padPt = max(sigmaPt * 2.6, 8.0)
        let expanded = CGRect(
            x: rectPt.origin.x - CGFloat(padPt),
            y: rectPt.origin.y + CGFloat(offsetYPt) - CGFloat(padPt),
            width: rectPt.width + CGFloat(padPt * 2),
            height: rectPt.height + CGFloat(padPt * 2)
        )
        let inst = UIInstanceGPU(
            rect: toPx(expanded),
            clipRect: toClipPx(clipPt),
            fillColor: color,
            params0: SIMD4<Float>(radiusPt * scale, 0, 3.0, opacity),
            params1: SIMD4<Float>(isLightMode ? 1.0 : 0.0, sigmaPt * scale, 0, scale),
            params2: SIMD4<Float>(padPt * scale, occluderOpaque ? 1.0 : 0.0, offsetYPt * scale, 0)
        )
        layerUI[layer.rawValue].append(inst)
    }

    // MARK: - Cards & Sprites

    /// Rounded card with a solid `tint` or an aspect-filled `rgbaTexture`, optional drop shadow,
    /// hover tilt + specular, bottom caption blur / scrim, and hairline or selection ring.
    public func addCard(
        _ rectPt: CGRect,
        radiusPt: Float = 14,
        border: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0.14),
        borderWidthPt: Float = 0.75,
        tint: SIMD4<Float> = SIMD4<Float>(0.12, 0.13, 0.17, 1.0),
        hoverAmount: Float = 0,
        tiltNorm: SIMD2<Float> = .zero,
        maxTiltRad: Float = 0.085,
        liftScale: Float = 1.0,
        shadowStrength: Float = 1.0,
        rgbaTexture: MTLTexture? = nil,
        uvRectOverride: SIMD4<Float>? = nil,
        captionBlurHeightPt: Float = 0,
        scrimStrength: Float = 0,
        selectionRingWidthPt: Float = 0,
        opacity: Float = 1.0,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .cards
    ) {
        guard rectPt.width > 1, rectPt.height > 1, opacity > 0.002 else { return }
        let mediaMode: Float
        let uvRect: SIMD4<Float>
        if let tex = rgbaTexture {
            mediaMode = 1.0
            uvRect = uvRectOverride ?? Self.aspectFillUV(
                mediaW: Float(tex.width),
                mediaH: Float(tex.height),
                targetW: Float(rectPt.width),
                targetH: Float(rectPt.height)
            )
        } else {
            mediaMode = 0.0
            uvRect = SIMD4<Float>(0, 0, 1, 1)
        }
        let inst = CardInstanceGPU(
            rect: toPx(rectPt),
            clipRect: toClipPx(clipPt),
            uvRect: uvRect,
            borderColor: border,
            tintColor: tint,
            params0: SIMD4<Float>(radiusPt * scale, borderWidthPt * scale, hoverAmount, opacity),
            params1: SIMD4<Float>(tiltNorm.x, tiltNorm.y, liftScale, shadowStrength),
            params2: SIMD4<Float>(mediaMode, 1.0, 0, time),
            params3: SIMD4<Float>(captionBlurHeightPt * scale, scrimStrength, 0.0, scale),
            params4: SIMD4<Float>(0.0, selectionRingWidthPt * scale, 0.0, maxTiltRad)
        )
        layerCards[layer.rawValue].append(CardDrawCommand(instance: inst, rgbaTexture: rgbaTexture))
    }

    /// Draws a transparent RGBA sprite with crisp alpha, optional vertical flip + reflection fade,
    /// optional nearest-neighbor sampling (pixel art), and optional color inversion.
    public func addIconSprite(
        _ rectPt: CGRect,
        texture: MTLTexture,
        opacity: Float = 1.0,
        flipY: Bool = false,
        reflectionFade: Float = 0.0,
        invert1Bit: Bool = false,
        nearestSampling: Bool = false,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .overlay
    ) {
        guard rectPt.width > 1, rectPt.height > 1, opacity > 0.002 else { return }
        let uvRect = flipY ? SIMD4<Float>(0, 1, 1, 0) : SIMD4<Float>(0, 0, 1, 1)
        let inst = CardInstanceGPU(
            rect: toPx(rectPt),
            clipRect: toClipPx(clipPt),
            uvRect: uvRect,
            borderColor: .zero,
            tintColor: .zero,
            params0: SIMD4<Float>(0, 0, 0, opacity),
            params1: SIMD4<Float>(0, 0, 1.0, 0),
            params2: SIMD4<Float>(4.0, 1.0, 0, time),
            params3: SIMD4<Float>(0, reflectionFade, nearestSampling ? 1.0 : 0.0, scale),
            params4: SIMD4<Float>(0, invert1Bit ? 1.0 : 0.0, 0, 0)
        )
        layerCards[layer.rawValue].append(CardDrawCommand(instance: inst, rgbaTexture: texture))
    }

    /// Appends a custom pre-built `UIInstanceGPU` directly into a render layer.
    public func appendUIInstance(_ inst: UIInstanceGPU, layer: RenderLayer = .baseChrome) {
        layerUI[layer.rawValue].append(inst)
    }

    // MARK: - Retina Text & Symbols

    private static func containsRTLScalar(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (v >= 0x0590 && v <= 0x08FF) || (v >= 0xFB1D && v <= 0xFDFF) || (v >= 0xFE70 && v <= 0xFEFF) {
                return true
            }
        }
        return false
    }

    private func appendGlyph(_ inst: GlyphInstanceGPU, vibrancy: GlyphVibrancy, layerIdx: Int, pageIdx: Int) {
        switch vibrancy {
        case .none:
            while layerGlyphs[layerIdx].count <= pageIdx { layerGlyphs[layerIdx].append([]) }
            layerGlyphs[layerIdx][pageIdx].append(inst)
        case .plusLighter:
            while layerVibrantLighterGlyphs[layerIdx].count <= pageIdx { layerVibrantLighterGlyphs[layerIdx].append([]) }
            layerVibrantLighterGlyphs[layerIdx][pageIdx].append(inst)
        case .plusDarker:
            while layerVibrantDarkerGlyphs[layerIdx].count <= pageIdx { layerVibrantDarkerGlyphs[layerIdx].append([]) }
            layerVibrantDarkerGlyphs[layerIdx][pageIdx].append(inst)
        }
    }

    @discardableResult
    public func drawText(
        _ text: String,
        xPt: Float,
        yPt: Float,
        role: FontRole = .regular,
        sizePt: CGFloat = 13,
        color: SIMD4<Float>,
        opacity: Float = 1.0,
        maxWidthPt: CGFloat? = nil,
        isRTL: Bool = false,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .baseChrome,
        vibrancy: GlyphVibrancy = .none
    ) -> Float {
        guard !text.isEmpty, opacity > 0.002 else { return 0 }
        let useDirectTruncate = !isRTL && maxWidthPt != nil && !Self.containsRTLScalar(text)
        let shaped: ShapedLine
        var directMaxW: Float? = nil
        if useDirectTruncate, let mw = maxWidthPt {
            guard mw > 4 else { return 0 }
            shaped = atlas.shapeLine(text: text, role: role, sizePt: sizePt, scale: scale, isRTL: false)
            if shaped.widthPt > Float(mw) {
                directMaxW = Float(mw)
            }
        } else {
            let fitted = maxWidthPt.map { atlas.truncateSingleLine(text: text, role: role, sizePt: sizePt, maxWidthPt: $0) } ?? text
            guard !fitted.isEmpty else { return 0 }
            shaped = atlas.shapeLine(text: fitted, role: role, sizePt: sizePt, scale: scale, isRTL: isRTL)
        }
        let clipPx = toClipPx(clipPt)
        let finalColor = SIMD4<Float>(color.x, color.y, color.z, color.w * opacity)
        let baselineYPx = floorf((yPt + shaped.ascentPt) * scale + 0.502)
        let originXPx = floorf(xPt * scale + 0.502) + shiftPx
        let vMode = Float(vibrancy.rawValue)
        let layerIdx = layer.rawValue

        @inline(__always)
        func emitGlyph(_ g: PositionedGlyph, xOffsetPt: Float) {
            let e = g.entry
            let gx = originXPx + floorf((g.xPt + xOffsetPt) * scale + 0.502) + floorf(e.bearingXPt * scale + 0.502)
            let gy = baselineYPx - floorf(g.yPt * scale + 0.502) - floorf(e.bearingYPt * scale + 0.502) - floorf(e.heightPt * scale + 0.502)
            let gw = (e.widthPt * scale).rounded()
            let gh = (e.heightPt * scale).rounded()
            let inst = GlyphInstanceGPU(
                rect: SIMD4<Float>(gx, gy, gw, gh),
                uvRect: SIMD4<Float>(e.u0, e.v0, e.u1, e.v1),
                color: finalColor,
                clipRect: clipPx,
                isColorGlyph: e.isColor ? 1.0 : 0.0,
                isR8Mono: e.isR8 ? 1.0 : 0.0,
                vibrancyMode: e.isColor ? 0.0 : vMode
            )
            appendGlyph(inst, vibrancy: e.isColor ? .none : vibrancy, layerIdx: layerIdx, pageIdx: e.pageIndex)
        }

        if let maxW = directMaxW {
            let ell = atlas.shapeLine(text: "…", role: role, sizePt: sizePt, scale: scale, isRTL: false)
            let availW = max(0, maxW - ell.widthPt)
            var lastRightPt: Float = 0
            for g in shaped.glyphs {
                let gRight = g.xPt + max(0, g.entry.bearingXPt) + g.entry.widthPt
                if gRight > availW { break }
                emitGlyph(g, xOffsetPt: 0)
                lastRightPt = max(lastRightPt, gRight)
            }
            let ellOrigin = lastRightPt > 0 ? (lastRightPt + 0.5) : 0
            for eg in ell.glyphs {
                emitGlyph(eg, xOffsetPt: ellOrigin)
            }
            return min(maxW, ellOrigin + ell.widthPt)
        } else {
            for g in shaped.glyphs {
                emitGlyph(g, xOffsetPt: 0)
            }
            return shaped.widthPt
        }
    }

    @discardableResult
    public func drawSymbol(
        _ name: String,
        centerXPt: Float,
        centerYPt: Float,
        pointSize: CGFloat = 14,
        drawScale: Float = 1.0,
        role: FontRole = .medium,
        color: SIMD4<Float>,
        opacity: Float = 1.0,
        clipPt: CGRect? = nil,
        layer: RenderLayer = .baseChrome,
        vibrancy: GlyphVibrancy = .none,
        keepsColor: Bool = false
    ) -> Bool {
        guard opacity > 0.002,
              let e = atlas.symbolEntry(name: name, pointSize: pointSize, role: role, scale: scale, keepsColor: keepsColor) else {
            return false
        }
        let clipPx = toClipPx(clipPt)
        let finalColor = SIMD4<Float>(color.x, color.y, color.z, color.w * opacity)
        let effScale = scale * max(0.05, drawScale)
        let gw: Float
        let gh: Float
        let gx: Float
        let gy: Float
        if abs(drawScale - 1.0) > 0.001 {
            // Preserve exact subpixel center during continuous GPU scale animations (zero 0.5px parity jitter)
            gw = e.widthPt * effScale
            gh = e.heightPt * effScale
            gx = centerXPt * scale - gw * 0.5 + shiftPx
            gy = centerYPt * scale - gh * 0.5
        } else {
            gw = (e.widthPt * scale).rounded()
            gh = (e.heightPt * scale).rounded()
            gx = (centerXPt * scale - gw * 0.5).rounded() + shiftPx
            gy = (centerYPt * scale - gh * 0.5).rounded()
        }
        let inst = GlyphInstanceGPU(
            rect: SIMD4<Float>(gx, gy, gw, gh),
            uvRect: SIMD4<Float>(e.u0, e.v0, e.u1, e.v1),
            color: finalColor,
            clipRect: clipPx,
            isColorGlyph: keepsColor ? 1 : 0,
            isR8Mono: 0,
            vibrancyMode: Float(vibrancy.rawValue)
        )
        appendGlyph(inst, vibrancy: vibrancy, layerIdx: layer.rawValue, pageIdx: e.pageIndex)
        return true
    }

    // MARK: - Math Helpers (Aspect-Fill, Card Projection, Glass Band Merging)

    public static func aspectFillUV(mediaW: Float, mediaH: Float, targetW: Float, targetH: Float) -> SIMD4<Float> {
        guard mediaW > 0, mediaH > 0, targetW > 0, targetH > 0 else {
            return SIMD4<Float>(0, 0, 1, 1)
        }
        let mediaAspect = mediaW / mediaH
        let targetAspect = targetW / targetH
        if mediaAspect > targetAspect {
            let frac = targetAspect / mediaAspect
            let pad = (1.0 - frac) * 0.5
            return SIMD4<Float>(pad, 0, 1.0 - pad, 1)
        } else {
            let frac = mediaAspect / targetAspect
            let pad = (1.0 - frac) * 0.5
            return SIMD4<Float>(0, pad, 1, 1.0 - pad)
        }
    }

    /// CPU mirror of `cardSurfaceVertex` projection so badges/labels ride in lockstep on tilted cards.
    public static func projectCardLocalPoint(
        localNorm: SIMD2<Float>,
        cardRectPt: CGRect,
        liftScale: Float,
        hoverAmount: Float,
        tiltNorm: SIMD2<Float>,
        maxTiltRad: Float
    ) -> CGPoint {
        let halfW = Float(cardRectPt.width) * 0.5 * liftScale
        let halfH = Float(cardRectPt.height) * 0.5 * liftScale
        let localX = (localNorm.x * 2.0 - 1.0) * halfW
        let localY = (localNorm.y * 2.0 - 1.0) * halfH

        let tiltX = -tiltNorm.y * maxTiltRad * hoverAmount
        let tiltY =  tiltNorm.x * maxTiltRad * hoverAmount

        let cy = cosf(tiltY), sy = sinf(tiltY)
        var p3 = SIMD3<Float>(localX * cy, localY, -localX * sy)
        let cx = cosf(tiltX), sx = sinf(tiltX)
        p3 = SIMD3<Float>(p3.x, p3.y * cx - p3.z * sx, p3.y * sx + p3.z * cx)

        let focal = max(max(halfW, halfH) * 5.2, 900.0)
        let clipW = max(focal - p3.z, 200.0) / focal
        let cxPt = Float(cardRectPt.midX) + p3.x / clipW
        let cyPt = Float(cardRectPt.midY) + p3.y / clipW
        return CGPoint(x: CGFloat(cxPt), y: CGFloat(cyPt))
    }

    /// Merges overlapping or nearby Liquid Glass rects into at most `maxBands` scissor bands
    /// for bounds tracking and coarse viewport coverage.
    public static func mergedGlassBands(
        _ rects: [SIMD4<Float>],
        viewportPx: SIMD2<Float>,
        maxBands: Int = 6
    ) -> [SIMD4<Float>] {
        guard !rects.isEmpty else { return [] }
        let inflatePx: Float = 48.0
        let mergePad: Float = 44.0
        var bands: [SIMD4<Float>] = []

        for r in rects {
            let minX = max(0, r.x - inflatePx)
            let minY = max(0, r.y - inflatePx)
            let maxX = min(viewportPx.x, r.x + r.z + inflatePx)
            let maxY = min(viewportPx.y, r.y + r.w + inflatePx)
            guard maxX > minX + 1, maxY > minY + 1 else { continue }
            var cand = SIMD4<Float>(minX, minY, maxX - minX, maxY - minY)

            var mergedIdx: Int?
            for i in 0..<bands.count {
                let b = bands[i]
                let overlapX = cand.x <= (b.x + b.z + mergePad) && (cand.x + cand.z + mergePad) >= b.x
                let overlapY = cand.y <= (b.y + b.w + mergePad) && (cand.y + cand.w + mergePad) >= b.y
                if overlapX && overlapY {
                    mergedIdx = i
                    break
                }
            }
            if let idx = mergedIdx {
                let b = bands[idx]
                let nx0 = min(b.x, cand.x)
                let ny0 = min(b.y, cand.y)
                let nx1 = max(b.x + b.z, cand.x + cand.z)
                let ny1 = max(b.y + b.w, cand.y + cand.w)
                cand = SIMD4<Float>(nx0, ny0, nx1 - nx0, ny1 - ny0)
                bands[idx] = cand
            } else {
                bands.append(cand)
            }
        }

        while bands.count > maxBands {
            var bestI = 0, bestJ = 1
            var bestArea = Float.greatestFiniteMagnitude
            for i in 0..<bands.count {
                for j in (i + 1)..<bands.count {
                    let a = bands[i], b = bands[j]
                    let nx0 = min(a.x, b.x), ny0 = min(a.y, b.y)
                    let nx1 = max(a.x + a.z, b.x + b.z), ny1 = max(a.y + a.w, b.y + b.w)
                    let area = (nx1 - nx0) * (ny1 - ny0)
                    if area < bestArea {
                        bestArea = area
                        bestI = i
                        bestJ = j
                    }
                }
            }
            let a = bands[bestI], b = bands[bestJ]
            let nx0 = min(a.x, b.x), ny0 = min(a.y, b.y)
            let nx1 = max(a.x + a.z, b.x + b.z), ny1 = max(a.y + a.w, b.y + b.w)
            bands[bestI] = SIMD4<Float>(nx0, ny0, nx1 - nx0, ny1 - ny0)
            bands.remove(at: bestJ)
        }
        return bands
    }
}
