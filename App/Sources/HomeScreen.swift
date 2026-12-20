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

final class HomeScreen: ZeroKitIOSPageController {
    static let headerHeight: CGFloat = 153
    private static let pagerHeight: CGFloat = 50

    var loadNext: (String) -> Void = { _ in }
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

    init(atlas: GlyphAtlas, scale: CGFloat, scrollView: UIScrollView) {
        self.scrollView = scrollView
        self.atlas = atlas
        self.scale = Float(scale)
        atlas.tracking[.semibold] = StoryRow.titleTracking
    }

    @concurrent static func layout(_ page: FeedPage, width: CGFloat, scale: CGFloat) async -> [StoryRow] {
        let now = Int(Date().timeIntervalSince1970)
        return page.items.compactMap { if case .story(let story) = $0 { StoryRow(story, width: width, scale: scale, now: now) } else { nil } }
    }

    func append(_ page: [StoryRow], next: String?) {
        incoming += page.filter { known.insert($0.id).inserted }
        self.next = next.flatMap { visited.insert($0).inserted ? $0 : nil }
        message = nil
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
                for count in [row.score, row.comments] { _ = atlas.shapeLine(text: count, role: .monoMedium, sizePt: 12, scale: scale) }
            default:
                if let name = row.avatar {
                    if Sprites.avatars[name] == nil { Sprites.avatars[name] = row.portrait?.source }
                    Sprites.ready = (name, row.portrait?.image)
                    _ = atlas.symbolEntry(name: name, pointSize: 30, scale: scale, keepsColor: true)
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

    func retry() {
        pagingFailed = false
        if rows.isEmpty { loadNext("/") }
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        let wasPreparing = !incoming.isEmpty
        prepareRows()
        let size = CGSize(width: viewportPt.width, height: safeArea.top + contentHeight + safeArea.bottom)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        let remaining = size.height - viewportPt.height - scrollView.contentOffset.y
        if let next, !pagingFailed, incoming.isEmpty, remaining < viewportPt.height * 4 { loadNext(next) }
        return wasPreparing || scrollView.isTracking || scrollView.isDecelerating
    }

    var open: (Story) -> Void = { _ in }

    func handleTap(id: String, pointPt: CGPoint) {
        if id.hasPrefix("story."), let i = Int(id.dropFirst(6)), i < rows.count { open(rows[i].row.story) } else { retry() }
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool, activeTouchPt: CGPoint?, pressedID: String?) {
        let pen = Pen(ctx: ctx, theme: isLightMode ? .light : .dark)
        let width = viewportPt.width, top = safeArea.top - scrollView.contentOffset.y
        ctx.clearColor = pen.theme.paper
        if top > 0 { pen.fill(CGRect(x: 0, y: 0, width: width, height: top), Theme.sky) }
        if top + Self.headerHeight > 0 { pen.header(width: width, y: top, isLight: isLightMode, masthead: Self.masthead, selected: 0) }

        for i in firstVisible(at: -top)..<rows.count {
            let (y, row) = rows[i]
            if y + top > viewportPt.height { break }
            draw(row, pen, width, y + top)
            ctx.registerHit(HitRegion(id: "story.\(i)", rectPt: CGRect(x: 0, y: y + top, width: width, height: row.height),
                                      clipRectPt: CGRect(x: 0, y: safeArea.top, width: width, height: viewportPt.height), label: row.story.title))
        }
        if next != nil, !rows.isEmpty {
            pen.text("More →", x: 25, middle: contentHeight - 25 + top, .mono, 13, pen.theme.active)
        }
        if let message {
            for (i, line) in atlas.wrapLines(text: message, role: .regular, sizePt: 15, maxWidthPt: width - 48).enumerated() {
                let x = (width - atlas.measureWidth(text: line.text, role: .regular, sizePt: 15)) / 2
                pen.text(line.text, x: x, middle: top + contentHeight + 60 + CGFloat(i) * 22, .regular, 15, pen.theme.muted)
            }
        }
        pen.fill(CGRect(x: 0, y: 0, width: width, height: safeArea.top), Theme.sky, layer: .overlay)
    }

    private func firstVisible(at offset: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if rows[middle].y + rows[middle].row.height <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func draw(_ row: StoryRow, _ pen: Pen, _ width: CGFloat, _ y: CGFloat) {
        let theme = pen.theme
        if row.isPinned {
            pen.fill(CGRect(x: 0, y: y, width: width, height: row.height - 1), theme.tint)
            pen.fill(CGRect(x: 0, y: y, width: 3, height: row.height - 1), theme.active)
            pen.fill(CGRect(x: StoryRow.left, y: y + 12.1, width: StoryRow.badgeWidth, height: 18.4), Theme.sun)
            pen.icon(.pin, 13, at: CGPoint(x: StoryRow.left + 10.5, y: y + 21.3), Theme.night)
            pen.text("Pinned", x: StoryRow.left + 20, middle: y + 21.3, .monoBold, 12, Theme.night)
        }
        pen.fill(CGRect(x: 0, y: y + row.height - 1, width: width, height: 1), theme.line)

        pen.icon(.up, 18, at: CGPoint(x: 21, y: y + 22), theme.muted)
        pen.centered(row.score, x: 21, middle: y + 46, theme.muted)
        pen.icon(.down, 18, at: CGPoint(x: 21, y: y + 70), theme.muted)

        if let badge = row.moderator { pen.fill(badge.offsetBy(dx: 0, dy: y), theme.active) }
        for text in row.texts {
            let color = switch text.tone {
            case .ink: theme.ink
            case .muted: theme.muted
            case .active: theme.active
            case .paper: theme.paper
            }
            pen.text(text.string, x: text.x, baseline: y + text.baseline, text.role, text.size, color)
        }
        if let avatar = row.avatar { pen.image(avatar, 30, at: CGPoint(x: row.avatarCenter.x, y: y + row.avatarCenter.y)) }

        let middle = y + (row.height - 1) / 2
        pen.icon(.bubble, 16, at: CGPoint(x: width - 63.5, y: middle - 7), theme.muted)
        pen.centered(row.comments, x: width - 63.5, middle: middle + 9, theme.muted)
        pen.icon(.save, 16, at: CGPoint(x: width - 19, y: middle - 7), theme.muted, opacity: 0.78)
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
    var alpha: Float = 1
    var clip: CGRect?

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

    func centered(_ string: String, x: CGFloat, middle: CGFloat, _ color: Color) {
        let width = ctx.atlas.measureWidth(text: string, role: .monoMedium, sizePt: 12)
        text(string, x: x - width / 2, middle: middle, .monoMedium, 12, color)
    }

    func icon(_ icon: Icon, _ size: CGFloat, at center: CGPoint, _ color: Color, opacity: Float = 1) {
        ctx.drawSymbol(icon.rawValue, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: color, opacity: opacity * alpha, clipPt: clip)
    }

    func image(_ name: String, _ size: CGFloat, at center: CGPoint) {
        ctx.drawSymbol(name, centerXPt: Float(center.x), centerYPt: Float(center.y), pointSize: size, color: Color(0xffffff), opacity: alpha, clipPt: clip, keepsColor: true)
    }
}

extension Pen {
    func header(width: CGFloat, y: CGFloat, isLight: Bool, masthead: (any MTLTexture)?, selected: Int?) {
        let pen = self, atlas = ctx.atlas
        if let masthead {
            pen.ctx.addIconSprite(CGRect(x: 0, y: y, width: width, height: 74), texture: masthead, nearestSampling: true, layer: .baseChrome)
        }
        pen.fill(CGRect(x: 0, y: y + 74, width: width, height: 79), Theme.night)
        pen.fill(CGRect(x: 0, y: y + 113, width: width, height: 1), Theme.nightLine)

        pen.icon(selected == nil ? .back : .search, 18, at: CGPoint(x: 27, y: y + 93.5), Theme.nightText)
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
        pen.icon(isLight ? .sun : .moon, 18, at: CGPoint(x: width - 25, y: y + 133.5), Theme.nightText)
    }
}
