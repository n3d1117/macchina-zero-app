#if os(macOS)
import AppKit
import Metal
import QuartzCore
import ZeroKitCore

@MainActor
public protocol ZeroKitMacPageController: AnyObject {
    func step(dt: Float, viewportPt: CGSize, safeArea: NSEdgeInsets, now: CFTimeInterval) -> Bool
    func buildScene(
        ctx: RenderContext,
        viewportPt: CGSize,
        safeArea: NSEdgeInsets,
        scale: Float,
        isLightMode: Bool,
        activeTouchPt: CGPoint?,
        pressedID: String?
    )
    func handleTap(id: String, pointPt: CGPoint)
}

public enum MacSymbolRasterizer {
    public static func rasterizer(_ name: String, _ pointSize: CGFloat, _ role: FontRole, _ scale: CGFloat) -> CGImage? {
        let weight: NSFont.Weight = switch role {
        case .medium, .serifMedium, .monoMedium: .medium
        case .semibold: .semibold
        case .bold, .monoBold, .boldItalic: .bold
        case .heavy: .heavy
        case .regular, .italic, .mono, .monoItalic, .digits: .regular
        }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight, scale: .medium).applying(.init(paletteColors: [.white]))) else { return nil }
        let size = symbol.size, scale = max(1, scale)
        guard let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        symbol.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

/// The Mac counterpart of `ZeroKitIOSCanvasView`: one `NSView` over a `CAMetalLayer`, drawn inside AppKit's own display pass.
@MainActor
public final class ZeroKitMacCanvasView: NSView, CALayerDelegate {
    private let metalLayer = CAMetalLayer()
    public let compositor: Compositor
    public let renderContext: RenderContext
    public weak var controller: ZeroKitMacPageController?
    /// Skips frames nothing asked for. For canvases that share the screen with a scrolling one.
    public var rendersOnChangeOnly = false
    public private(set) var isLightMode = false
    public private(set) var lastScene: RenderScene?
    public private(set) var lastMetrics = PerfMetrics()
    /// Off for canvases that only draw, below a scroll view or a page that takes the clicks.
    public var isUserInteractionEnabled = true
    /// Whether dragging where nothing can be clicked moves the window.
    public var movesWindow = false

    private var link: CADisplayLink?
    private var isDirty = true
    private var hasDrawn = false
    private var isDrawing = false
    private var lastTick: CFTimeInterval = 0
    private var lastActivity = CACurrentMediaTime()
    private let start = CACurrentMediaTime()
    private var down: String?

    /// Real views over the canvas, such as text fields, for VoiceOver to read first.
    public var accessibleViews: [NSView] = []
    public var onAccessibilityFocus: (CGRect) -> Void = { _ in }
    public var accessibilityActions: (String) -> [NSAccessibilityCustomAction] = { _ in [] }
    private var axElements: [String: CanvasElement] = [:]
    private var axOrder: [CanvasElement] = []
    private var axGeneration: UInt64 = 0
    private var generation: UInt64 = 0

    public var afterDraw: (() -> Void)?
    public var pressedID: String? {
        didSet { if pressedID != oldValue { requestRender() } }
    }

    public init(frame: CGRect = .zero, device: MTLDevice? = nil, symbolRasterizer: @escaping SymbolRasterizer = MacSymbolRasterizer.rasterizer) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else { throw CompositorError.failedToCreateCommandQueue }
        compositor = try Compositor(device: device, symbolRasterizer: symbolRasterizer)
        renderContext = RenderContext(atlas: compositor.atlas)
        super.init(frame: frame)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = true
        metalLayer.isOpaque = true
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        metalLayer.delegate = self
        syncAppearance()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func makeBackingLayer() -> CALayer { metalLayer }
    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        syncAppearance()
        let link = displayLink(target: self, selector: #selector(fired))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTick = 0
        requestRender()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearance()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestRender()
    }

    public override func setFrameSize(_ size: NSSize) {
        let isNew = size != frame.size
        super.setFrameSize(size)
        guard isNew else { return }
        needsLayout = true
        requestRender()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        requestRender()
    }

    private func syncAppearance() {
        let isLight = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        guard isLight != isLightMode else { return }
        isLightMode = isLight
        requestRender()
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    // MARK: Drawing

    /// Draws in this pass of the run loop, together with whatever AppKit moved in it, or on the next refresh if this one already has its frame.
    public func requestRender() {
        isDirty = true
        lastActivity = CACurrentMediaTime()
        link?.isPaused = !canShow
        if !hasDrawn, !isDrawing { metalLayer.setNeedsDisplay() }
    }

    public func renderNow() {
        requestRender()
        metalLayer.setNeedsDisplay()
        metalLayer.displayIfNeeded()
    }

    private var canShow: Bool { bounds.width > 1 && bounds.height > 1 && !isHiddenOrHasHiddenAncestor }

    @objc private func fired(_ link: CADisplayLink) {
        guard canShow else { return rest() }
        hasDrawn = false
        metalLayer.setNeedsDisplay()
    }

    /// AppKit never asks a Metal layer's view to update it, so Core Animation does.
    public func display(_ layer: CALayer) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        isDrawing = true
        defer { isDrawing = false }
        let time = link.map { max($0.targetTimestamp, CACurrentMediaTime()) } ?? CACurrentMediaTime()
        let dt = lastTick > 0 ? Float(max(1.0 / 240, min(1.0 / 20, time - lastTick))) : 1.0 / 120
        lastTick = time
        compositor.atlas.beginFrame()
        let animating = controller?.step(dt: dt, viewportPt: bounds.size, safeArea: safeAreaInsets, now: time) ?? false
        if isDirty || animating || lastScene?.isAnimating == true {
            lastActivity = CACurrentMediaTime()
        } else if rendersOnChangeOnly || CACurrentMediaTime() - lastActivity > 30 {
            return rest()
        }
        let size = CGSize(width: max(2, (bounds.width * scale).rounded()), height: max(2, (bounds.height * scale).rounded()))
        metalLayer.contentsScale = scale
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        guard let drawable = metalLayer.nextDrawable() else { return }
        isDirty = false
        hasDrawn = canShow
        renderContext.beginFrame(viewportPt: bounds.size, scale: Float(scale), isLightMode: isLightMode, time: Float(time - start))
        controller?.buildScene(ctx: renderContext, viewportPt: bounds.size, safeArea: safeAreaInsets, scale: Float(scale), isLightMode: isLightMode, activeTouchPt: nil, pressedID: pressedID)
        var scene = renderContext.finishScene()
        generation &+= 1
        lastMetrics = compositor.encode(scene: scene, drawable: drawable, presentsWithTransaction: true)
        scene.releaseGeometryStorage()
        lastScene = scene
        let done = afterDraw
        afterDraw = nil
        done?()
    }

    private func rest() {
        link?.isPaused = true
        hasDrawn = false
        lastTick = 0
    }

    // MARK: Pointer

    private func region(_ event: NSEvent) -> HitRegion? { lastScene?.hitTest(pointPt: convert(event.locationInWindow, from: nil)) }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self && !isUserInteractionEnabled ? nil : hit
    }

    public override func mouseDown(with event: NSEvent) {
        down = region(event)?.id
        pressedID = down
        if down == nil, movesWindow { window?.performDrag(with: event) }
    }

    public override func mouseDragged(with event: NSEvent) { pressedID = down != nil && region(event)?.id == down ? down : nil }

    public override func mouseUp(with event: NSEvent) {
        let up = region(event)?.id
        if let down, down == up { controller?.handleTap(id: down, pointPt: convert(event.locationInWindow, from: nil)) }
        down = nil
        pressedID = nil
        requestRender()
    }

    public override func mouseMoved(with event: NSEvent) {
        guard isUserInteractionEnabled else { return }
        guard let root = window?.contentView, root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) === self else { return pressedID = nil }
        let region = region(event)
        pressedID = region?.id
        (region?.isClickable == true ? NSCursor.pointingHand : .arrow).set()
    }

    public override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    /// What a secondary click on a region offers.
    public var menuItems: (String) -> [NSMenuItem] = { _ in [] }

    public override func menu(for event: NSEvent) -> NSMenu? {
        guard let region = region(event), case let items = menuItems(region.id), !items.isEmpty else { return nil }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        return menu
    }

    public override func mouseExited(with event: NSEvent) {
        guard isUserInteractionEnabled else { return }
        pressedID = nil
        NSCursor.arrow.set()
    }

    // MARK: VoiceOver

    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }

    public override func accessibilityChildren() -> [Any]? {
        refreshAccessibility()
        return accessibleViews.filter { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 } + axOrder
    }

    public override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        refreshAccessibility()
        for view in accessibleViews where !view.isHiddenOrHasHiddenAncestor && view.accessibilityFrame().contains(point) { return view.accessibilityHitTest(point) }
        return axOrder.last { $0.accessibilityFrame().contains(point) } ?? self
    }

    fileprivate func refreshAccessibility() {
        guard let scene = lastScene, axGeneration != generation else { return }
        axGeneration = generation
        axOrder = []
        var kept: [String: CanvasElement] = [:]
        for region in scene.hitRegions where region.isEnabled && !region.label.isEmpty {
            let frame = region.clipRectPt.map(region.rectPt.intersection) ?? region.rectPt
            guard !frame.isNull, frame.width >= 2, frame.height >= 2 else { continue }
            if let first = kept[region.id] {
                first.rect = first.rect.union(frame)
                continue
            }
            let element = axElements[region.id] ?? CanvasElement()
            element.update(region, frame, self)
            kept[region.id] = element
            axOrder.append(element)
        }
        axElements = kept
    }
}

private final class CanvasElement: NSAccessibilityElement {
    var rect = CGRect.zero
    private var region: HitRegion?
    private weak var canvas: ZeroKitMacCanvasView?

    @MainActor func update(_ region: HitRegion, _ rect: CGRect, _ canvas: ZeroKitMacCanvasView) {
        (self.region, self.rect, self.canvas) = (region, rect, canvas)
        setAccessibilityParent(canvas)
        setAccessibilityIdentifier(region.id)
        let role: NSAccessibility.Role = switch region.role {
        case .button, .tab, .toggle: .button
        case .popUpButton: .popUpButton
        case .slider: .slider
        case .link: .link
        case .image: .image
        default: .staticText
        }
        setAccessibilityRole(role)
        // VoiceOver reads the value of static text, and the label of everything else.
        setAccessibilityLabel(role == .staticText ? nil : region.label)
        setAccessibilityValue(role == .staticText ? [region.label, region.value].compactMap(\.self).joined(separator: ", ") : region.value)
        setAccessibilitySelected(region.isSelected)
        setAccessibilityEnabled(region.value != "dimmed")
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated {
            guard let canvas, let window = canvas.window else { return .zero }
            return window.convertToScreen(canvas.convert(rect, to: nil))
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        nonisolated(unsafe) var actions: [NSAccessibilityCustomAction] = []
        MainActor.assumeIsolated { actions = region.flatMap { canvas?.accessibilityActions($0.id) } ?? [] }
        return actions
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
            guard let region, region.isInteractive, let canvas else { return false }
            canvas.controller?.handleTap(id: region.id, pointPt: CGPoint(x: rect.midX, y: rect.midY))
            canvas.requestRender()
            return true
        }
    }

    override func setAccessibilityFocused(_ isFocused: Bool) {
        super.setAccessibilityFocused(isFocused)
        if isFocused { MainActor.assumeIsolated { canvas?.onAccessibilityFocus(rect) } }
    }
}

extension HitRegion {
    public var isClickable: Bool { isInteractive && !label.isEmpty && ![.staticText, .heading, .image].contains(role) }
}
#endif
