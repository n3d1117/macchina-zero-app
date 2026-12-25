import Metal
import MZCore
#if os(macOS)
import AppKit
import ZeroKitMac
#else
import UIKit
import ZeroKitIOS
#endif
import ZeroKitCore

/// The banner pinned above every page. It shrinks as the page scrolls and gains a back arrow below the first page.
final class Masthead: NSObject, ZeroKitIOSPageController {
    /// What the banner adds below the status bar.
    private(set) static var height: CGFloat = 74
    /// Wide pages have room to keep it whole.
    private(set) static var shrink: CGFloat = 30
    /// On a folding phone the status bar is as tall as the banner, which sits beside the camera and the clock.
    private(set) static var isStrip = false
    private(set) static var strip: CGFloat = 74
    private static let compact: CGFloat = 54
    private static let shortFade = 4

    static func fit(width: CGFloat, inset: CGFloat) {
        isStrip = inset >= 74
        height = isStrip ? 0 : width > 690 ? 84 : 74
        shrink = isStrip || width > 690 ? 0 : 30
        strip = isStrip ? inset : height
    }

    private static let recheck: TimeInterval = 6 * 3600

    static func collapse(_ offset: CGFloat) -> CGFloat { shrink == 0 ? 0 : min(1, max(0, offset / 60)) }

    static func edge(_ ctx: RenderContext, safeArea: UIEdgeInsets, offset: CGFloat, tint: Color) {
        let bar = Float(safeArea.top - shrink * collapse(offset))
        ctx.setScrollEdgePocket(barHeightPt: (bar + 6) / 0.72, pocketExtentPt: bar + 40, intensity: Float(min(1, max(0, offset / 30))),
                                maskSigmaPt: 11, tintColor: Color(tint.x, tint.y, tint.z, 0.4))
    }

    let canvas = try! ZeroKitIOSCanvasView { name, size, _, scale in
        MainActor.assumeIsolated { Sprites.rasterize(name, size, scale) }
    }
    private unowned let navigation: UINavigationController
    private var state = State()
    private var inset: CGFloat = 0
    private var width: CGFloat = 0
    private var margin: CGFloat = 0
    private var clear: (left: CGFloat, right: CGFloat) = (0, 0)
    private var strip: CGFloat = 0
    /// Where the drawing starts, and where its 74 points of lettering do.
    private var skyTop: CGFloat { Self.isStrip ? 0 : inset }
    private var top: CGFloat { skyTop + (strip - 74) / 2 }
    private var left: CGFloat { max(margin + (Self.height > 74 ? 11 : 0), clear.left) }
    private var isLeaving = false
    private var showsHistory = false
    private var transition: (upper: CanvasViewController, under: CanvasViewController)?

    private struct State: Equatable {
        var collapse: CGFloat = 0
        var depth: CGFloat = 0
        var leaving: CGFloat = 0
        /// The chat covers the banner as it slides in: where its edge is, and how far it has pushed the page below.
        var covered: CGFloat?
        var pushed: CGFloat = 0
    }

    private struct Sprite {
        let rect: CGRect
        let texture: any MTLTexture
    }
    private var sky: Sprite?
    private var live: (sky: any MTLTexture, bare: (any MTLTexture)?, veils: [[any MTLTexture]], rect: CGRect, pixel: CGFloat)?
    private var skyColor = Theme.sky
    private var computer, logo, tagline: Sprite?
    private var pair: LiveSky.Pair?
    private var refreshing: Task<Void, Never>?
    private var checked = Date.distantPast

    init(_ navigation: UINavigationController) {
        self.navigation = navigation
        super.init()
        canvas.controller = self
        canvas.rendersOnChangeOnly = true
        #if os(iOS)
        canvas.addInteraction(UIContextMenuInteraction(delegate: self))
        #endif
        #if os(iOS)
        canvas.accessibilityActions = { [weak self] id in
            guard let self, id == "back", history.count > 1 else { return [] }
            return history.map { page in UIAccessibilityCustomAction(name: page.title ?? "") { [weak self] _ in self?.pop(to: page) ?? false } }
        }
        #else
        canvas.menuItems = { [weak self] id in
            guard let self, id == "back" else { return [] }
            return history.map { page in ActionItem(page.title ?? "") { [weak self] in _ = self?.pop(to: page) } }
        }
        #endif
    }

    func layout(width: CGFloat, inset: CGFloat, margin: CGFloat, clear: (left: CGFloat, right: CGFloat)) {
        guard width > 0, width != self.width || inset != self.inset || margin != self.margin || clear != self.clear || Self.strip != strip else { return }
        let isSame = width == self.width && Self.strip == strip
        (self.inset, self.margin, self.clear, strip) = (inset, margin, clear, Self.strip)
        canvas.resize(CGSize(width: width, height: inset + Self.height))
        place()
        guard !isSame else { return canvas.requestRender() }
        self.width = width
        let scale = canvas.traitCollection.displayScale
        logo = sprite(PixelArt.logo(scale: scale))
        tagline = sprite(PixelArt.tagline(scale: scale))
        if let pair = LiveSky.cached() {
            show(pair)
        } else {
            sky = sprite(PixelArt.sunset(width: width, scale: scale))
            computer = sprite(PixelArt.computer(hat: nil, scale: scale))
        }
        canvas.requestRender()
        refresh()
    }

    // MARK: Art

    func refresh(_ html: Data? = nil) {
        guard width > 0 else { return }
        if html != nil { checked = .now }
        let previous = refreshing, width = width, height = strip, body = Self.shrink == 0 ? 12 : strip - Self.compact + 12, wordmark = PixelArt.cursor.offsetBy(dx: left, dy: top - skyTop)
        refreshing = Task {
            await previous?.value
            // A window being resized only needs its last size drawn.
            guard width == self.width, height == strip else { return }
            if let pair = await LiveSky.draw(html: html, width: width, height: height, bodyClearance: body, wordmark: wordmark),
               pair != self.pair { show(pair) }
        }
    }

    func returned() {
        refresh()
        guard checked.timeIntervalSinceNow < -Self.recheck else { return }
        checked = .now
        Task {
            if let html = try? await MZClient().load("/") { refresh(html) } else { checked = .distantPast }
        }
    }

    /// Collapsing dissolves the top of the drawing, and fades in a copy without a sun or moon that would sit in what's left of the dissolve.
    private func show(_ pair: LiveSky.Pair) {
        let frame = pair.sky
        if computer == nil || frame.hat != self.pair?.sky.hat { computer = sprite(PixelArt.computer(hat: frame.hat, scale: canvas.traitCollection.displayScale)) }
        self.pair = pair
        Sprites.hat = frame.hat
        func upload(_ frame: LiveSky.Frame) -> (any MTLTexture)? { texture(frame.pixels, width: frame.width, height: frame.height, bytesPerRow: frame.width * 4) }
        let veils = (Self.shortFade...LiveSky.fade).map { rows in
            (0..<4).compactMap { phase in
                texture(LiveSky.veil(width: frame.width, rows: rows, phase: phase, color: frame.backdrop), width: frame.width, height: rows, bytesPerRow: frame.width * 4)
            }
        }
        guard let texture = upload(frame), veils.allSatisfy({ $0.count == 4 }) else { return }
        let pixel = strip / CGFloat(frame.height - LiveSky.fade)
        live = (texture, pair.bare.flatMap { $0.width == frame.width && $0.height == frame.height ? upload($0) : nil }, veils,
                CGRect(x: 0, y: -pixel * CGFloat(LiveSky.fade), width: width, height: pixel * CGFloat(frame.height)), pixel)
        sky = nil
        skyColor = Color(frame.backdrop)
        canvas.requestRender()
    }

    private func sprite(_ art: (rect: CGRect, image: CGImage?)) -> Sprite? {
        guard let image = art.image, let data = image.dataProvider?.data as Data? else { return nil }
        return texture(data, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow).map { Sprite(rect: art.rect, texture: $0) }
    }

    private func texture(_ data: Data, width: Int, height: Int, bytesPerRow: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        let texture = canvas.compositor.device.makeTexture(descriptor: descriptor)
        data.withUnsafeBytes { texture?.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bytesPerRow) }
        return texture
    }

    // MARK: Motion

    func update() {
        if isMoving || measure() != state { canvas.requestRender() }
    }

    #if os(macOS)
    private let isMoving = false

    private func measure() -> State {
        isLeaving = false
        return navigation.topViewController.map(settled) ?? state
    }
    #else
    private var isMoving: Bool { navigation.transitionCoordinator != nil }

    private func measure() -> State {
        guard let coordinator = navigation.transitionCoordinator else {
            transition = nil
            isLeaving = false
            return navigation.topViewController.map(settled) ?? state
        }
        if transition == nil, let from = coordinator.viewController(forKey: .from) as? CanvasViewController,
           let to = coordinator.viewController(forKey: .to) as? CanvasViewController {
            transition = navigation.viewControllers.contains(from) ? (to, from) : (from, to)
        }
        guard let transition, let root = navigation.view.layer.presentation(),
              let layer = transition.upper.viewIfLoaded?.layer.presentation() else { return state }
        let edge = layer.convert(CGPoint.zero, to: root).x, shown = 1 - min(1, max(0, edge / navigation.view.bounds.width))
        let upper = settled(transition.upper, depth: 1), under = settled(transition.under, depth: depth(transition.under)), width = navigation.view.bounds.width
        if transition.upper is ChatViewController || transition.under is ChatViewController {
            let isUpper = transition.upper is ChatViewController, page = isUpper ? transition.under : transition.upper, state = isUpper ? under : upper
            let pushed = page.viewIfLoaded?.layer.presentation()?.convert(CGPoint.zero, to: root).x ?? 0
            return State(collapse: state.collapse, depth: state.depth, covered: isUpper ? max(0, edge) : width, pushed: pushed)
        }
        return State(collapse: under.collapse + (upper.collapse - under.collapse) * shown, depth: under.depth + (upper.depth - under.depth) * shown,
                     leaving: isLeaving ? shown : 0)
    }

    #endif

    private func settled(_ page: UIViewController) -> State { settled(page, depth: depth(page)) }

    private func depth(_ page: UIViewController) -> CGFloat { page === navigation.viewControllers.first ? 0 : (page as? HomeViewController)?.search?.base.map(depth) ?? 1 }

    private func settled(_ page: UIViewController, depth: CGFloat) -> State {
        if page is ChatViewController { return State(collapse: 0, depth: depth, covered: 0) }
        return State(collapse: (page as? CanvasViewController).map { page in
            let offset = page.scrollView.contentOffset.y
            return Self.collapse((page as? HomeViewController)?.search?.offset(offset) ?? offset)
        } ?? 0, depth: depth)
    }

    private func place() {
        canvas.center = CGPoint(x: canvas.bounds.width / 2 + state.pushed, y: canvas.bounds.height / 2 - Self.shrink * state.collapse)
        canvas.isHidden = state.covered.map { $0 <= 0 } ?? false
        #if os(iOS)
        guard let covered = state.covered, covered < navigation.view.bounds.width else { return canvas.layer.mask = nil }
        let mask = canvas.layer.mask ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.backgroundColor = CGColor(gray: 0, alpha: 1)
        mask.frame = CGRect(x: 0, y: 0, width: max(0, margin + covered - state.pushed), height: canvas.bounds.height)
        canvas.layer.mask = mask
        CATransaction.commit()
        #endif
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let new = measure(), changed = new != state
        state = new
        if changed { place() }
        return changed || isMoving
    }

    // MARK: Drawing

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        var pen = Pen(ctx: ctx, theme: .dark, pressed: pressedID)
        let collapse = state.collapse, top = top + Self.shrink * collapse, left = left, shift = left + 36 * state.depth
        ctx.clearColor = skyColor
        if let live {
            let rect = live.rect.offsetBy(dx: 0, dy: skyTop), cut = Int(((strip - Self.compact) * collapse / live.pixel).rounded())
            ctx.addIconSprite(rect, texture: live.sky, nearestSampling: true, layer: .baseChrome)
            if let bare = live.bare, collapse > 0 { ctx.addIconSprite(rect, texture: bare, opacity: Float(collapse), nearestSampling: true, layer: .baseChrome) }
            if cut > 0 {
                let rows = Int((CGFloat(LiveSky.fade) - CGFloat(LiveSky.fade - Self.shortFade) * collapse).rounded())
                let start = cut + LiveSky.fade - rows
                let veil = CGRect(x: 0, y: rect.minY + CGFloat(start) * live.pixel, width: rect.width, height: CGFloat(rows) * live.pixel)
                ctx.addRect(CGRect(x: 0, y: 0, width: rect.width, height: veil.minY), fill: skyColor, layer: .cards)
                ctx.addIconSprite(veil, texture: live.veils[rows - Self.shortFade][start & 3], nearestSampling: true, layer: .cards)
            }
        } else if let sky {
            ctx.addIconSprite(sky.rect.offsetBy(dx: 0, dy: skyTop), texture: sky.texture, nearestSampling: true, layer: .baseChrome)
        }
        if let computer {
            let size = 1 - 0.2 * collapse, middle = CGPoint(x: 32.5 + shift, y: top + 37 - 20 * collapse)
            let rect = CGRect(x: middle.x + (computer.rect.minX - 32.5) * size, y: middle.y + (computer.rect.minY - 37) * size,
                              width: computer.rect.width * size, height: computer.rect.height * size)
            ctx.addIconSprite(rect, texture: computer.texture, nearestSampling: collapse == 0, layer: .cardOverlays)
        }
        if let logo { ctx.addIconSprite(logo.rect.offsetBy(dx: shift, dy: top - 14 * collapse), texture: logo.texture, nearestSampling: true, layer: .cardOverlays) }
        if let tagline {
            ctx.addIconSprite(tagline.rect.offsetBy(dx: shift, dy: top - 15 * collapse), texture: tagline.texture, opacity: Float(max(0, 1 - 2 * collapse)),
                              nearestSampling: true, layer: .cardOverlays)
        }
        pen.alpha = Float(state.depth)
        let back = CGRect(x: left, y: top, width: 48, height: viewportPt.height - top)
        let press = pressedID == "back" ? 1 : state.leaving
        if press > 0 { ctx.addRect(back, fill: Theme.nightText, opacity: 0.25 * Float(press), layer: .cardOverlays) }
        if !showsHistory { pen.icon(.back, 20, at: CGPoint(x: left + 23, y: top + 37 - 20 * collapse), Theme.nightText) }
        if state.depth == 1 { pen.hit("back", back, role: .link, label: "Back", highlights: false) }
        pen.alpha = 1
        if state.depth == 1 {
            pen.hit("home", CGRect(x: left + 48, y: top, width: 192 + shift - left + 36, height: viewportPt.height - top), role: .link, label: "Macchina Zero, Home", highlights: false)
        } else {
            pen.hit("title", CGRect(x: left + 56, y: top, width: 220, height: viewportPt.height - top), role: .heading, label: "Macchina Zero", isInteractive: false)
        }
        if let mining = Session.shared.mining { draw(mining, pen, right: viewportPt.width - max(margin, clear.right) - 10, middle: top + 33 - 13 * collapse) }
    }

    private func draw(_ mining: Session.Mining, _ pen: Pen, right: CGFloat, middle: CGFloat) {
        var pen = pen
        pen.layer = .cardOverlays
        let (text, label, color) = switch mining {
        case .solving: ("Mining…", "Mining streetcred", Color(0xffffff))
        case .earned(let count): ("+\(count)", "Earned \(count) streetcred", Theme.sun)
        }
        let width = 42 + pen.ctx.atlas.measureWidth(text: text, role: .monoBold, sizePt: 12)
        let box = CGRect(x: right - width, y: middle - 16, width: width, height: 32)
        pen.fill(box.insetBy(dx: -2, dy: -2), Theme.sun)
        pen.fill(box, Theme.night)
        pen.image("coin", 20, at: CGPoint(x: box.minX + 18, y: middle))
        pen.text(text, x: box.minX + 34, middle: middle, .monoBold, 12, color)
        pen.hit("mining", box, role: .staticText, label: label, isInteractive: false)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        if id == "back", let page = history.first { _ = pop(to: page) }
        if id == "home", let root = history.last { _ = pop(to: root) }
    }

    // MARK: History

    private var history: [UIViewController] { navigation.viewControllers.dropLast().reversed() }

    private func pop(to page: UIViewController) -> Bool {
        guard !isMoving, history.contains(page) else { return false }
        navigation.popToViewController(page, animated: true)
        isLeaving = true
        state.leaving = 1
        canvas.requestRender()
        return true
    }

    #if os(iOS)
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard canvas.lastScene?.hitTest(pointPt: location)?.id == "back", navigation.transitionCoordinator == nil else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: (self?.history ?? []).map { page in
                UIAction(title: page.title ?? "", subtitle: (page as? CanvasViewController)?.subtitle) { [weak self, weak page] _ in if let page { _ = self?.pop(to: page) } }
            })
        })
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        showsHistory = true
        canvas.requestRender()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        let end = { [weak self] in
            self?.showsHistory = false
            self?.canvas.requestRender()
        }
        if let animator { animator.addCompletion(end) } else { end() }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        let scale = canvas.traitCollection.displayScale
        guard let image = PixelArt.icon(Icon.back.rawValue, size: 20, scale: scale) else { return nil }
        let arrow = UIImageView(image: UIImage(cgImage: image, scale: scale, orientation: .up).withRenderingMode(.alwaysTemplate))
        arrow.tintColor = UIColor(red: CGFloat(Theme.nightText.x), green: CGFloat(Theme.nightText.y), blue: CGFloat(Theme.nightText.z), alpha: 1)
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = UIBezierPath()
        let middle = CGPoint(x: left + 23, y: top + 37 + (Self.shrink - 20) * state.collapse)
        return UITargetedPreview(view: arrow, parameters: parameters, target: UIPreviewTarget(container: canvas, center: middle))
    }
    #endif
}

#if os(iOS)
extension Masthead: UIContextMenuInteractionDelegate {}
#endif
