#if os(iOS)
import CoreGraphics
import Foundation
import Metal
import QuartzCore
import UIKit
import ZeroKitCore

/// Thin iOS controller protocol paired with `ZeroKitIOSCanvasView` (1 UIView, 0 UIKit widgets).
@MainActor
public protocol ZeroKitIOSPageController: AnyObject {
    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool
    func buildScene(
        ctx: RenderContext,
        viewportPt: CGSize,
        safeArea: UIEdgeInsets,
        scale: Float,
        isLightMode: Bool,
        activeTouchPt: CGPoint?,
        pressedID: String?
    )
    func handleTap(id: String, pointPt: CGPoint)
    func handleTouchBegan(pointPt: CGPoint, time: CFTimeInterval) -> Bool
    func handleTouchMoved(pointPt: CGPoint, time: CFTimeInterval)
    func handleTouchEnded(pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool)
    func handleTouchBegan(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval) -> Bool
    func handleTouchMoved(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval)
    func handleTouchEnded(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool)
    func shouldAllowPinch(at pointPt: CGPoint) -> Bool
    func handlePinch(delta: Float, centerPt: CGPoint, began: Bool, ended: Bool)
}

public extension ZeroKitIOSPageController {
    func handleTouchBegan(pointPt: CGPoint, time: CFTimeInterval) -> Bool { false }
    func handleTouchMoved(pointPt: CGPoint, time: CFTimeInterval) {}
    func handleTouchEnded(pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool) {}
    func handleTouchBegan(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval) -> Bool {
        handleTouchBegan(pointPt: pointPt, time: time)
    }
    func handleTouchMoved(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval) {
        handleTouchMoved(pointPt: pointPt, time: time)
    }
    func handleTouchEnded(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool) {
        handleTouchEnded(pointPt: pointPt, time: time, cancelled: cancelled)
    }
    func shouldAllowPinch(at pointPt: CGPoint) -> Bool { false }
    func handlePinch(delta: Float, centerPt: CGPoint, began: Bool, ended: Bool) {}
}

/// Native iOS SF Symbol rasterizer bridging UIKit's SF Symbol vector engine into `GlyphAtlas`.
public enum IOSSymbolRasterizer {
    public static func rasterizer(_ name: String, _ pointSize: CGFloat, _ role: FontRole, _ scale: CGFloat) -> CGImage? {
        let weight: UIImage.SymbolWeight = switch role {
        case .medium, .serifMedium, .monoMedium: .medium
        case .semibold: .semibold
        case .bold, .monoBold, .boldItalic: .bold
        case .heavy: .heavy
        case .regular, .italic, .mono, .monoItalic, .digits: .regular
        }
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
        guard let sym = UIImage(systemName: name, withConfiguration: cfg) else { return nil }
        let sz = sym.size
        guard sz.width > 0 && sz.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1.0, scale)
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: sz, format: format)
        let img = renderer.image { _ in
            UIColor.white.set()
            sym.withRenderingMode(.alwaysTemplate).draw(in: CGRect(origin: .zero, size: sz))
        }
        return img.cgImage
    }
}

/// Single `UIView` Metal host for iOS / iPadOS (120 Hz ProMotion `CADisplayLink`, true 0 Hz idle,
/// Display P3 `CAMetalLayer`, direct touch routing, and lazy `UIAccessibilityElement` projection).
@MainActor
public final class ZeroKitIOSCanvasView: UIView, UIGestureRecognizerDelegate {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    public let compositor: Compositor
    public let renderContext: RenderContext
    public weak var controller: ZeroKitIOSPageController?

    public var onAppearanceDidChange: ((Bool) -> Void)?
    public var isLightMode: Bool = false {
        didSet {
            if oldValue != isLightMode {
                onAppearanceDidChange?(isLightMode)
                requestRender()
            }
        }
    }
    public var followSystemAppearance: Bool = true
    /// Skips frames nothing asked for. For canvases that share the screen with a scrolling one.
    public var rendersOnChangeOnly = false
    public private(set) var lastScene: RenderScene?
    public private(set) var lastMetrics: PerfMetrics = PerfMetrics()

    private var updateLink: UIUpdateLink?
    private var isDirty: Bool = true
    private var lastTickTime: CFTimeInterval = 0
    private var lastActivityTime: CFTimeInterval = CACurrentMediaTime()
    private var startTime: CFTimeInterval = CACurrentMediaTime()

    private struct TrackedTouch {
        var downPt: CGPoint
        var currentPt: CGPoint
        var pressedID: String?
        var claimed: Bool
        var tapDisqualified: Bool = false
    }
    private var trackedTouches: [ObjectIdentifier: TrackedTouch] = [:]
    private var primaryTouchID: ObjectIdentifier?
    private var activeTouchPt: CGPoint?
    private var pressedHitID: String?
    private var pinchRecognizer: UIPinchGestureRecognizer?
    private var lastPinchScale: CGFloat = 1.0
    private var isPinchActive: Bool = false
    private var axElements: [String: CanvasAccessibilityElement] = [:]
    private var orderedAXElements: [CanvasAccessibilityElement] = []
    /// Real views over the canvas, such as text fields, for VoiceOver to read first.
    public var accessibleViews: [UIView] = []
    public var onAccessibilityScroll: (UIAccessibilityScrollDirection) -> Bool = { _ in false }
    public var onAccessibilityFocus: (CGRect) -> Void = { _ in }
    public var accessibilityActions: (String) -> [UIAccessibilityCustomAction] = { _ in [] }
    public var pressedID: String? {
        get { pressedHitID }
        set {
            guard newValue != pressedHitID else { return }
            pressedHitID = newValue
            requestRender()
        }
    }
    private var cachedAXGeneration: UInt64 = 0
    private var sceneGeneration: UInt64 = 0

    public init(frame: CGRect = .zero, device: MTLDevice? = nil, symbolRasterizer: @escaping SymbolRasterizer = IOSSymbolRasterizer.rasterizer) throws {
        guard let dev = device ?? MTLCreateSystemDefaultDevice() else {
            throw CompositorError.failedToCreateCommandQueue
        }
        let comp = try Compositor(device: dev, symbolRasterizer: symbolRasterizer)
        self.compositor = comp
        self.renderContext = RenderContext(atlas: comp.atlas)
        super.init(frame: frame)

        isOpaque = true
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = false

        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIScene.willEnterForegroundNotification, object: nil)

        metalLayer.device = dev
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = true
        metalLayer.isOpaque = true

        syncAppearanceFromTraitCollection()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ZeroKitIOSCanvasView, _) in
            self.syncAppearanceFromTraitCollection()
        }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        pinch.delegate = self
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesBegan = false
        pinch.delaysTouchesEnded = false
        addGestureRecognizer(pinch)
        pinchRecognizer = pinch
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopUpdateLink()
        } else {
            syncAppearanceFromTraitCollection()
            setupUpdateLinkIfNeeded()
            requestRender()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        syncLayerGeometry()
        requestRender()
    }

    public override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        requestRender()
    }

    private func syncAppearanceFromTraitCollection() {
        guard followSystemAppearance else { return }
        let light = (traitCollection.userInterfaceStyle == .light)
        if light != isLightMode {
            isLightMode = light
        }
    }

    private func currentScale() -> Float {
        Float(max(1.0, window?.screen.scale ?? UIScreen.main.scale))
    }

    private func syncLayerGeometry() {
        let scale = CGFloat(currentScale())
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        let size = CGSize(width: max(2, (bounds.width * scale).rounded()), height: max(2, (bounds.height * scale).rounded()))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    /// Draws inside UIKit's own update, after scroll views have moved, so content and UIKit never drift apart.
    private func setupUpdateLinkIfNeeded() {
        guard updateLink == nil, window != nil else { return }
        let link = UIUpdateLink(view: self)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.addAction(to: .beforeCATransactionCommit) { [weak self] _, info in self?.tick(info.estimatedPresentationTime) }
        link.isEnabled = true
        updateLink = link
    }

    private func stopUpdateLink() {
        updateLink?.isEnabled = false
        updateLink = nil
    }

    @objc private func willEnterForeground() {
        lastTickTime = 0
        requestRender()
    }

    public func requestRender() {
        isDirty = true
        lastActivityTime = CACurrentMediaTime()
        setupUpdateLinkIfNeeded()
        updateLink?.requiresContinuousUpdates = true
    }

    public func renderNow() {
        requestRender()
        tick(CACurrentMediaTime())
        // Only the first of two frames drawn in one transaction is shown.
        requestRender()
    }

    private func tick(_ time: CFTimeInterval) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let dt = lastTickTime > 0 ? Float(max(1.0 / 240.0, min(1.0 / 20.0, time - lastTickTime))) : 1.0 / 120.0
        lastTickTime = time

        compositor.atlas.beginFrame()
        let animating = controller?.step(dt: dt, viewportPt: bounds.size, safeArea: safeAreaInsets, now: time) ?? false
        if rendersOnChangeOnly, !isDirty, !animating {
            updateLink?.requiresContinuousUpdates = false
            return
        }
        if isDirty || animating || lastScene?.isAnimating == true {
            lastActivityTime = CACurrentMediaTime()
            updateLink?.requiresContinuousUpdates = true
        } else if CACurrentMediaTime() - lastActivityTime > 30 {
            updateLink?.requiresContinuousUpdates = false
            return
        }
        guard let drawable = metalLayer.nextDrawable() else { return }
        isDirty = false
        render(into: drawable, time: time)
    }

    private func render(into drawable: any CAMetalDrawable, time: CFTimeInterval) {
        let scale = currentScale()
        renderContext.beginFrame(viewportPt: bounds.size, scale: scale, isLightMode: isLightMode, time: Float(time - startTime))
        controller?.buildScene(
            ctx: renderContext,
            viewportPt: bounds.size,
            safeArea: safeAreaInsets,
            scale: scale,
            isLightMode: isLightMode,
            activeTouchPt: activeTouchPt,
            pressedID: pressedHitID
        )
        var scene = renderContext.finishScene()
        sceneGeneration &+= 1
        lastMetrics = compositor.encode(scene: scene, drawable: drawable, presentsWithTransaction: true)
        scene.releaseGeometryStorage()
        lastScene = scene
    }

    // MARK: - Direct Single-UIView Simultaneous Multi-Touch & Pinch Routing

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pinchRecognizer {
            return controller?.shouldAllowPinch(at: touch.location(in: self)) ?? false
        }
        return true
    }

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchRecognizer {
            guard gestureRecognizer.numberOfTouches >= 2 else { return false }
            let p0 = gestureRecognizer.location(ofTouch: 0, in: self)
            let p1 = gestureRecognizer.location(ofTouch: 1, in: self)
            return (controller?.shouldAllowPinch(at: p0) ?? false) && (controller?.shouldAllowPinch(at: p1) ?? false)
        }
        return true
    }

    @objc private func onPinch(_ gr: UIPinchGestureRecognizer) {
        let center = gr.location(in: self)
        switch gr.state {
        case .began:
            isPinchActive = true
            lastPinchScale = max(0.05, gr.scale)
            // Permanently disqualify all participating pinch touches from tap dispatch on lift
            for tid in trackedTouches.keys {
                if let pt = trackedTouches[tid]?.currentPt,
                   (controller?.shouldAllowPinch(at: pt) ?? false) {
                    trackedTouches[tid]?.pressedID = nil
                    trackedTouches[tid]?.tapDisqualified = true
                }
            }
            if let pid = primaryTouchID, trackedTouches[pid]?.tapDisqualified == true {
                pressedHitID = nil
            }
            controller?.handlePinch(delta: 0, centerPt: center, began: true, ended: false)
            requestRender()
        case .changed:
            for tid in trackedTouches.keys {
                if let pt = trackedTouches[tid]?.currentPt,
                   (controller?.shouldAllowPinch(at: pt) ?? false) {
                    trackedTouches[tid]?.pressedID = nil
                    trackedTouches[tid]?.tapDisqualified = true
                }
            }
            let curScale = max(0.05, gr.scale)
            let ratio = curScale / max(0.05, lastPinchScale)
            lastPinchScale = curScale
            let logDelta = Float(log2(ratio))
            // Normalized log2 zoom delta (delta * 1.55 == log2 change), clamped per event
            let normalizedDelta = max(-0.45, min(0.45, logDelta / 1.55))
            controller?.handlePinch(delta: normalizedDelta, centerPt: center, began: false, ended: false)
            requestRender()
        case .ended, .cancelled, .failed:
            isPinchActive = false
            lastPinchScale = 1.0
            controller?.handlePinch(delta: 0, centerPt: center, began: false, ended: true)
            requestRender()
        default:
            break
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let tid = ObjectIdentifier(touch)
            let pt = touch.location(in: self)
            let hit = lastScene?.hitTest(pointPt: pt)
            let claimed = controller?.handleTouchBegan(id: tid, pointPt: pt, time: touch.timestamp) ?? false
            trackedTouches[tid] = TrackedTouch(downPt: pt, currentPt: pt, pressedID: hit?.id, claimed: claimed)
            if primaryTouchID == nil {
                primaryTouchID = tid
                activeTouchPt = pt
                pressedHitID = hit?.id
            }
        }
        requestRender()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let tid = ObjectIdentifier(touch)
            guard var tr = trackedTouches[tid] else { continue }
            let pt = touch.location(in: self)
            tr.currentPt = pt
            if hypot(pt.x - tr.downPt.x, pt.y - tr.downPt.y) > 8 {
                tr.pressedID = nil
                tr.tapDisqualified = true
            }
            trackedTouches[tid] = tr
            if tid == primaryTouchID {
                activeTouchPt = pt
                pressedHitID = tr.pressedID
            }
            if tr.claimed {
                controller?.handleTouchMoved(id: tid, pointPt: pt, time: touch.timestamp)
            }
        }
        requestRender()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let tid = ObjectIdentifier(touch)
            guard let tr = trackedTouches.removeValue(forKey: tid) else { continue }
            let pt = touch.location(in: self)
            let wasTap = hypot(pt.x - tr.downPt.x, pt.y - tr.downPt.y) <= 8
            if tr.claimed {
                controller?.handleTouchEnded(id: tid, pointPt: pt, time: touch.timestamp, cancelled: false)
            }
            if !tr.tapDisqualified, !isPinchActive, wasTap, let id = tr.pressedID {
                controller?.handleTap(id: id, pointPt: pt)
            }
            if tid == primaryTouchID {
                primaryTouchID = trackedTouches.keys.first
                activeTouchPt = primaryTouchID.flatMap { trackedTouches[$0]?.currentPt }
                pressedHitID = primaryTouchID.flatMap { trackedTouches[$0]?.pressedID }
            }
        }
        requestRender()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let tid = ObjectIdentifier(touch)
            guard let tr = trackedTouches.removeValue(forKey: tid) else { continue }
            let pt = touch.location(in: self)
            if tr.claimed {
                controller?.handleTouchEnded(id: tid, pointPt: pt, time: touch.timestamp, cancelled: true)
            }
            if tid == primaryTouchID {
                primaryTouchID = trackedTouches.keys.first
                activeTouchPt = primaryTouchID.flatMap { trackedTouches[$0]?.currentPt }
                pressedHitID = primaryTouchID.flatMap { trackedTouches[$0]?.pressedID }
            }
        }
        requestRender()
    }

    // MARK: - Lazy iOS VoiceOver Accessibility Projection (1 UIView -> Full Semantic Tree)

    public override var accessibilityElements: [Any]? {
        get {
            refreshAccessibility()
            return accessibleViews.filter { !$0.isHidden && $0.alpha > 0 } + orderedAXElements
        }
        set {}
    }

    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool { onAccessibilityScroll(direction) }

    fileprivate func refreshAccessibility() {
        guard let scene = lastScene, cachedAXGeneration != sceneGeneration else { return }
        cachedAXGeneration = sceneGeneration
        orderedAXElements = []
        var kept: [String: CanvasAccessibilityElement] = [:]
        for region in scene.hitRegions where region.isEnabled && !region.label.isEmpty {
            let frame = region.clipRectPt.map(region.rectPt.intersection) ?? region.rectPt
            guard !frame.isNull, frame.width >= 2, frame.height >= 2 else { continue }
            if let first = kept[region.id] {
                first.accessibilityFrameInContainerSpace = first.accessibilityFrameInContainerSpace.union(frame)
                continue
            }
            let element = axElements[region.id] ?? CanvasAccessibilityElement(accessibilityContainer: self)
            element.update(region, frame: frame)
            kept[region.id] = element
            orderedAXElements.append(element)
        }
        axElements = kept
    }
}

private final class CanvasAccessibilityElement: UIAccessibilityElement {
    private var region: HitRegion?
    private var canvas: ZeroKitIOSCanvasView? { accessibilityContainer as? ZeroKitIOSCanvasView }

    func update(_ region: HitRegion, frame: CGRect) {
        self.region = region
        accessibilityIdentifier = region.id
        accessibilityLabel = region.label
        accessibilityValue = region.value
        accessibilityFrameInContainerSpace = frame
        let role: UIAccessibilityTraits = switch region.role {
        case .button, .tab, .toggle, .popUpButton: .button
        case .slider: .adjustable
        case .link: .link
        case .image: .image
        case .progressIndicator: .updatesFrequently
        case .heading: .header
        case .staticText: .staticText
        default: []
        }
        accessibilityTraits = region.isSelected ? role.union(.selected) : role
    }

    override var accessibilityFrame: CGRect {
        get {
            canvas?.refreshAccessibility()
            return super.accessibilityFrame
        }
        set { super.accessibilityFrame = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { region.flatMap { canvas?.accessibilityActions($0.id) } }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let region, region.isInteractive, let canvas else { return false }
        canvas.controller?.handleTap(id: region.id, pointPt: CGPoint(x: region.rectPt.midX, y: region.rectPt.midY))
        canvas.requestRender()
        return true
    }

    override func accessibilityElementDidBecomeFocused() {
        canvas?.refreshAccessibility()
        canvas?.onAccessibilityFocus(accessibilityFrameInContainerSpace)
    }
}

#endif
