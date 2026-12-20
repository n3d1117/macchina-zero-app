import Metal
import MZCore
import UIKit
import ZeroKitCore
import ZeroKitIOS

enum Sprites {
    static var avatars: [String: Avatar] = [:]
    static var ready: (name: String, image: CGImage?)?

    static func rasterize(_ name: String, _ size: CGFloat, _ scale: CGFloat) -> CGImage? {
        if let ready, ready.name == name { return ready.image }
        if let avatar = avatars[name] { return PixelArt.avatar(avatar, size: size, scale: scale) }
        if name == "deleted" { return PixelArt.deleted(size: size, scale: scale) }
        return PixelArt.icon(name, size: size, scale: scale)
    }
}

final class HomeScreen: CanvasPage {
    static let headerHeight: CGFloat = 153
    private static let pagerHeight: CGFloat = 50

    var loadNext: (String) -> Void = { _ in }
    var back: () -> Void = {}
    private let path: String
    private let scrollView: UIScrollView
    private var message: String?
    private var pagingFailed = false
    private var contentHeight = headerHeight
    private var rows: [(y: CGFloat, row: StoryRow)] = []
    private var incoming: ArraySlice<StoryRow> = []
    private var prepared = 0
    private var known: Set<Int> = []
    private var next: String?
    private var visited: Set<String> = []
    static var masthead: (any MTLTexture)?
    private let atlas: GlyphAtlas
    private let scale: Float
    var zoom: Zoom

    init(path: String, atlas: GlyphAtlas, scale: CGFloat, zoom: Zoom, scrollView: UIScrollView) {
        self.path = path
        self.scrollView = scrollView
        self.atlas = atlas
        self.scale = Float(scale)
        self.zoom = zoom
        atlas.tracking[.semibold] = StoryRow.titleTracking
    }

    @concurrent static func layout(_ stories: [Story], width: CGFloat, scale: CGFloat, zoom: Zoom) async -> [StoryRow] {
        let now = Int(Date().timeIntervalSince1970)
        return stories.map { StoryRow($0, width: width, scale: scale, zoom: zoom, now: now) }
    }

    func stale(_ zoom: Zoom) -> [Story] { (rows.map(\.row) + incoming).filter { $0.zoom != zoom }.map(\.story) }

    func replace(_ fresh: [StoryRow]) {
        let fresh = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let offset = scrollView.contentOffset.y, anchor = firstVisible(at: offset)
        let part = anchor < rows.count ? (offset - rows[anchor].y) / rows[anchor].row.height : 0
        var y = Self.headerHeight
        for i in rows.indices {
            if var row = fresh[rows[i].row.id] {
                row.portrait = nil
                rows[i].row = row
            }
            rows[i].y = y
            y += rows[i].row.height
        }
        incoming = incoming.map { fresh[$0.id] ?? $0 }[...]
        prepared = 0
        if anchor < rows.count, part >= 0, offset > 0 { scrollView.contentOffset.y = rows[anchor].y + part * rows[anchor].row.height }
    }

    func append(_ page: [StoryRow], next: String?) {
        incoming += page.filter { known.insert($0.id).inserted }
        self.next = next.flatMap { visited.insert($0).inserted ? $0 : nil }
        message = rows.isEmpty && incoming.isEmpty ? "No posts yet." : nil
    }

    /// Rows only appear once their glyphs are in the atlas, so drawing never waits for rasterization.
    private func prepareRows() {
        let deadline = CACurrentMediaTime() + 0.0015
        while var row = incoming.first, CACurrentMediaTime() < deadline {
            switch prepared {
            case row.texts.indices:
                let text = row.texts[prepared]
                _ = atlas.shapeLine(text: text.string, role: text.role, sizePt: text.size, scale: scale)
            case row.texts.count:
                for count in [row.score, row.comments] { _ = atlas.shapeLine(text: count, role: .monoMedium, sizePt: row.zoom.icon(12), scale: scale) }
            default:
                if let name = row.avatar {
                    if Sprites.avatars[name] == nil { Sprites.avatars[name] = row.portrait?.source }
                    Sprites.ready = (name, row.portrait?.image)
                    _ = atlas.symbolEntry(name: name, pointSize: row.zoom.icon(30), scale: scale, keepsColor: true)
                    Sprites.ready = nil
                    row.portrait = nil
                }
                incoming.removeFirst()
                rows.append((bottom, row))
                prepared = -1
            }
            prepared += 1
        }
        contentHeight = bottom + (next == nil || rows.isEmpty ? 0 : Self.pagerHeight)
    }

    private var bottom: CGFloat { rows.last.map { $0.y + $0.row.height } ?? Self.headerHeight }

    func fail() {
        pagingFailed = true
        if rows.isEmpty { message = "Could not load Macchina Zero. Tap to try again." }
    }

    private func messageLines(_ message: String, width: CGFloat) -> [String] {
        atlas.wrapLines(text: message, role: .regular, sizePt: zoom(15), maxWidthPt: width - 48).map(\.text)
    }

    private func messageHeight(_ lines: Int) -> CGFloat { max(160, 60 + CGFloat(lines) * zoom(22) + 30) }

    func retry() {
        pagingFailed = false
        if rows.isEmpty { loadNext(path) }
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let wasPreparing = !incoming.isEmpty
        prepareRows()
        let messageRoom = message.map { messageHeight(messageLines($0, width: viewportPt.width).count) } ?? 0
        let size = CGSize(width: viewportPt.width, height: safeArea.top + contentHeight + messageRoom + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        let remaining = size.height - viewportPt.height - scrollView.contentOffset.y
        if let next, !pagingFailed, incoming.isEmpty, remaining < viewportPt.height * 4 { loadNext(next) }
        return stepSelection(now) || wasPreparing || scrollView.isTracking || scrollView.isDecelerating
    }

    var open: (Story) -> Void = { _ in }

    // MARK: Selection

    private var selected: Int?
    private var strength: CGFloat = 0
    private var fade: (from: CGFloat, start: CFTimeInterval)?
    var transition: (() -> CGFloat)?

    func reselect() {
        transition = nil
        fade = nil
        strength = 1
    }

    func deselect() {
        transition = nil
        fade = (strength, CACurrentMediaTime())
    }

    private func stepSelection(_ now: CFTimeInterval) -> Bool {
        guard selected != nil else { return false }
        if let transition {
            strength = 1 - transition()
        } else if let fade {
            let t = min(1, max(0, now - fade.start) / 0.35)
            strength = fade.from * (1 - t)
            if t == 1 {
                selected = nil
                self.fade = nil
            }
        } else {
            return false
        }
        return true
    }

    func browsed(_ id: String) {
        if let i = Int(id.dropFirst(6)), i < rows.count { Visited.insert(rows[i].row.id) }
    }

    func handleTap(id: String, pointPt: CGPoint) {
        if id == "back" { return back() }
        guard id.hasPrefix("story."), let i = Int(id.dropFirst(6)), i < rows.count else { return retry() }
        selected = rows[i].row.id
        reselect()
        open(rows[i].row.story)
    }

    func menu(for id: String) -> Menu? {
        guard id.hasPrefix("story."), let i = Int(id.dropFirst(6)), i < rows.count else { return nil }
        let story = rows[i].row.story, link = CanvasViewController.item(story.id)
        return Menu(items: [.open] + (story.url.flatMap(URL.init(string:)).map { [.browse($0)] } ?? []) + [.copyLink(link), .share(link)])
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        draw(ctx, viewportPt, top: safeArea.top - scrollView.contentOffset.y, isLightMode: isLightMode, pressedID: pressedID)
        ctx.addRect(CGRect(x: 0, y: 0, width: viewportPt.width, height: safeArea.top), fill: Theme.sky, layer: .overlay)
    }

    func draw(_ ctx: RenderContext, _ viewportPt: CGSize, top: CGFloat, isLightMode: Bool, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark, pressed: pressedID)
        let width = viewportPt.width
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.sky) }
        if top + Self.headerHeight > 0 {
            pen.header(width: width, y: top, masthead: Self.masthead, selected: path == "/" ? 0 : path == "/new" ? 1 : nil, back: path != "/")
            if path != "/" { pen.hit("back", CGRect(x: 0, y: top + 74, width: 54, height: 39), label: "Back", radius: 0, tint: Theme.nightText) }
        }

        for i in firstVisible(at: -top - pen.margin)..<rows.count {
            let (y, row) = rows[i]
            if y + top > viewportPt.height + pen.margin { break }
            let rect = CGRect(x: 0, y: y + top, width: width, height: row.height), id = "story.\(i)", isVisited = Visited.contains(row.id)
            draw(row, pen, width, y + top, isVisited: isVisited)
            if row.id == selected, pressedID != id { pen.highlight(rect, strength: Float(strength)) }
            pen.hit(id, rect, label: row.label, value: isVisited ? "visited" : nil, radius: 0)
        }
        if next != nil, !rows.isEmpty {
            pen.text("More →", x: 25, middle: contentHeight - 25 + top, .mono, 13, pen.theme.active)
        }
        if let message {
            let lines = messageLines(message, width: width)
            pen.hit("retry", CGRect(x: 0, y: top + contentHeight, width: width, height: messageHeight(lines.count)), label: message)
            for (i, line) in lines.enumerated() {
                let x = (width - atlas.measureWidth(text: line, role: .regular, sizePt: zoom(15))) / 2
                pen.text(line, x: x, middle: top + contentHeight + 60 + CGFloat(i) * zoom(22), .regular, zoom(15), pen.theme.muted)
            }
        }
    }

    private func firstVisible(at offset: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if rows[middle].y + rows[middle].row.height <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func draw(_ row: StoryRow, _ pen: Pen, _ width: CGFloat, _ y: CGFloat, isVisited: Bool) {
        let theme = pen.theme, zoom = row.zoom, left = row.left
        if row.isPinned {
            let badge = CGRect(origin: CGPoint(x: left, y: y + 12.1), size: row.badgeSize)
            pen.fill(CGRect(x: 0, y: y, width: width, height: row.height - 1), theme.tint)
            pen.fill(CGRect(x: 0, y: y, width: 3, height: row.height - 1), theme.active)
            pen.fill(badge, Theme.sun)
            pen.icon(.pin, zoom(13), at: CGPoint(x: left + zoom(10.5), y: badge.midY), Theme.night)
            pen.text("Pinned", x: left + zoom(20), middle: badge.midY, .monoBold, zoom(12), Theme.night)
        }
        pen.fill(CGRect(x: 0, y: y + row.height - 1, width: width, height: 1), theme.line)

        pen.votes(row.score, zoom, x: zoom.icon(21), top: y + zoom.icon(22), step: 24)

        if let badge = row.moderator { pen.fill(badge.offsetBy(dx: 0, dy: y), theme.active) }
        for text in row.texts {
            let color = switch text.tone {
            case .ink: isVisited ? theme.muted : theme.ink
            case .muted: theme.muted
            case .active: theme.active
            case .paper: theme.paper
            }
            pen.text(text.string, x: text.x, baseline: y + text.baseline, text.role, text.size, color)
        }
        if let avatar = row.avatar { pen.image(avatar, zoom.icon(30), at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }

        if let footer = row.footer {
            pen.icon(.bubble, zoom.icon(16), at: CGPoint(x: left + zoom.icon(8), y: y + footer), theme.muted)
            pen.text(row.comments, x: left + zoom.icon(22), middle: y + footer, .monoMedium, zoom.icon(12), theme.muted)
            pen.icon(.save, zoom.icon(16), at: CGPoint(x: left + zoom.icon(70), y: y + footer), theme.muted, opacity: 0.78)
            return
        }
        let middle = y + (row.height - 1) / 2
        pen.icon(.bubble, zoom.icon(16), at: CGPoint(x: width - zoom.icon(63.5), y: middle - zoom.icon(7)), theme.muted)
        pen.centered(row.comments, x: width - zoom.icon(63.5), middle: middle + zoom.icon(9), zoom.icon(12), theme.muted)
        pen.icon(.save, zoom.icon(16), at: CGPoint(x: width - zoom.icon(19), y: middle - zoom.icon(7)), theme.muted, opacity: 0.78)
    }

    func loadMasthead(width: CGFloat, scale: CGFloat) async {
        Self.masthead = await Self.texture(width: width, scale: scale, device: atlas.device)
    }

    @concurrent private static func texture(width: CGFloat, scale: CGFloat, device: any MTLDevice) async -> (any MTLTexture)? {
        guard let image = PixelArt.masthead(width: width, scale: scale), let data = image.dataProvider?.data as Data? else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        data.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.bytesPerRow)
        }
        return texture
    }
}

struct Pen {
    let ctx: RenderContext
    let theme: Theme
    var pressed: String?
    var alpha: Float = 1
    var clip: CGRect?
    let margin: CGFloat

    init(ctx: RenderContext, theme: Theme, pressed: String?) {
        self.ctx = ctx
        self.theme = theme
        self.pressed = pressed
        margin = UIAccessibility.isVoiceOverRunning ? ctx.viewportPt.height : 0
    }

    func hit(_ id: String, _ rect: CGRect, role: AXRole = .button, label: String = "", value: String? = nil, z: Int = 0,
             isInteractive: Bool = true, highlights: Bool = true, radius: Float = 6, tint: Color? = nil) {
        ctx.registerHit(HitRegion(id: id, rectPt: rect, clipRectPt: clip, zOrder: z, role: role, label: label, value: value,
                                  isEnabled: alpha > 0.5, isInteractive: isInteractive))
        if isInteractive, highlights, pressed == id { highlight(rect, radius: radius, tint: tint) }
    }

    func highlight(_ rect: CGRect, radius: Float = 0, tint: Color? = nil, strength: Float = 1) {
        ctx.addRect(rect, radiusPt: radius, fill: tint ?? theme.active, opacity: 0.16 * alpha * strength, clipPt: clip)
    }

    func fill(_ rect: CGRect, _ color: Color, layer: RenderLayer = .baseChrome) {
        ctx.addRect(rect, fill: color, opacity: alpha, clipPt: clip, layer: layer)
    }

    func text(_ string: String, x: CGFloat, baseline: CGFloat, _ role: FontRole, _ size: CGFloat, _ color: Color) {
        let ascent = CTFontGetAscent(ctx.atlas.font(role: role, sizePt: size))
        ctx.drawText(string, xPt: Float(x), yPt: Float(baseline - ascent), role: role, sizePt: size, color: color, opacity: alpha, clipPt: clip)
    }

    func text(_ string: String, x: CGFloat, middle: CGFloat, _ role: FontRole, _ size: CGFloat, _ color: Color) {
        let cap = CTFontGetCapHeight(ctx.atlas.font(role: role, sizePt: size))
        text(string, x: x, baseline: middle + cap / 2, role, size, color)
    }

    func centered(_ string: String, x: CGFloat, middle: CGFloat, _ size: CGFloat, _ color: Color) {
        let width = ctx.atlas.measureWidth(text: string, role: .monoMedium, sizePt: size)
        text(string, x: x - width / 2, middle: middle, .monoMedium, size, color)
    }

    func votes(_ score: String, _ zoom: Zoom, x: CGFloat, top: CGFloat, step: CGFloat) {
        icon(.up, zoom.icon(18), at: CGPoint(x: x, y: top), theme.muted)
        centered(score, x: x, middle: top + zoom.icon(step), zoom.icon(12), theme.muted)
        icon(.down, zoom.icon(18), at: CGPoint(x: x, y: top + zoom.icon(step * 2)), theme.muted)
    }

    func icon(_ icon: Icon, _ size: CGFloat, at center: CGPoint, _ color: Color, opacity: Float = 1) {
        ctx.drawSymbol(icon.rawValue, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: color, opacity: opacity * alpha, clipPt: clip)
    }

    func image(_ name: String, _ size: CGFloat, at center: CGPoint) {
        ctx.drawSymbol(name, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: Color(0xffffff), opacity: alpha, clipPt: clip, keepsColor: true)
    }
}

extension Pen {
    func header(width: CGFloat, y: CGFloat, masthead: (any MTLTexture)?, selected: Int?, back: Bool) {
        let pen = self, atlas = ctx.atlas
        if let masthead {
            pen.ctx.addIconSprite(CGRect(x: 0, y: y, width: width, height: 74), texture: masthead, nearestSampling: true, layer: .baseChrome)
        }
        pen.fill(CGRect(x: 0, y: y + 74, width: width, height: 79), Theme.night)
        pen.fill(CGRect(x: 0, y: y + 113, width: width, height: 1), Theme.nightLine)

        pen.icon(back ? .back : .search, 18, at: CGPoint(x: 27, y: y + 93.5), Theme.nightText)
        pen.fill(CGRect(x: 58, y: y + 83, width: 84.2, height: 25), Theme.sunShadow)
        pen.fill(CGRect(x: 56, y: y + 81, width: 84.2, height: 25), Theme.sun)
        pen.icon(.plus, 16, at: CGPoint(x: 69, y: y + 93.5), Theme.night)
        pen.text("Submit", x: 84, middle: y + 93.5, .monoMedium, 13, Theme.night)
        let login = atlas.measureWidth(text: "Log in", role: .monoMedium, sizePt: 13)
        pen.text("Log in", x: width - 13 - login, middle: y + 93.5, .monoMedium, 13, Theme.nightText)

        var x: CGFloat = 13
        let gap = min(26, max(9, width / 4 - 71))
        for (i, tab) in ["Top", "New", "Comments", "Communities"].enumerated() {
            let w = atlas.measureWidth(text: tab, role: .monoMedium, sizePt: 13)
            pen.text(tab, x: x, middle: y + 133.5, .monoMedium, 13, i == selected ? Theme.sun : Theme.nightText)
            if i == selected { pen.fill(CGRect(x: x, y: y + 150, width: w, height: 3), Theme.sun) }
            x += w + gap
        }
    }
}
