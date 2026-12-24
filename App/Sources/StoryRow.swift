import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MZCore
import ZeroKitCore

nonisolated enum Fonts {
    static func font(_ role: FontRole, _ size: CGFloat) -> CTFont {
        switch role {
        case .mono: UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .monoMedium: UIFont.monospacedSystemFont(ofSize: size, weight: .semibold)
        case .monoBold: UIFont.monospacedSystemFont(ofSize: size, weight: .bold)
        case .medium: UIFont.systemFont(ofSize: size, weight: .medium)
        case .semibold: UIFont.systemFont(ofSize: size, weight: .semibold)
        case .bold: UIFont.systemFont(ofSize: size, weight: .bold)
        case .italic:
            CTFontCreateCopyWithSymbolicTraits(CTFontCreateUIFontForLanguage(.system, size, nil)!, size, nil, .italicTrait, .italicTrait)
                ?? CTFontCreateUIFontForLanguage(.system, size, nil)!
        case .digits: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        case .monoItalic:
            CTFontCreateCopyWithSymbolicTraits(UIFont.monospacedSystemFont(ofSize: size, weight: .regular), size, nil, .italicTrait, .italicTrait)
                ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .boldItalic:
            CTFontCreateCopyWithSymbolicTraits(UIFont.systemFont(ofSize: size, weight: .bold), size, nil, .italicTrait, .italicTrait)
                ?? UIFont.systemFont(ofSize: size, weight: .bold)
        default: UIFont.systemFont(ofSize: size)
        }
    }

    static func width(_ string: String, _ role: FontRole, _ size: CGFloat) -> CGFloat {
        let text = NSAttributedString(string: string, attributes: [.init(kCTFontAttributeName as String): font(role, size)])
        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
    }

    static func fit(_ string: String, _ role: FontRole, _ size: CGFloat, in room: CGFloat) -> String {
        guard width(string, role, size) > room else { return string }
        var cut = string
        while cut.count > 1, width(cut + "…", role, size) > room { cut.removeLast() }
        return cut + "…"
    }
}

nonisolated struct StoryRow {
    enum Tone { case ink, muted, active, paper, voted, night, gain, string }

    struct Text {
        var string: String
        var x, baseline: CGFloat
        var role: FontRole
        var size: CGFloat
        var tone: Tone
    }

    static let titleTracking: CGFloat = -0.012

    let story: Story
    let zoom: Zoom
    let id: Int
    let isPinned: Bool
    let score, comments: String
    let avatar: String?
    var portrait: (source: Avatar, image: CGImage?)?
    private(set) var texts: [Text] = []
    private(set) var moderator: CGRect?
    private(set) var avatarCenter = CGPoint.zero
    private(set) var footer: CGFloat?
    private(set) var author: CGRect?
    private(set) var tag: CGRect?
    private(set) var edit: CGRect?
    private(set) var delete: CGRect?
    private(set) var anonymize: CGRect?
    private(set) var report: CGRect?
    let label: String
    private(set) var height: CGFloat = 0

    var left: CGFloat { zoom.icon(zoom.isWide ? 57 : 43) }
    var votes: CGFloat { zoom.icon(zoom.isWide ? 37 : 21) }
    var badgeSize: CGSize { CGSize(width: zoom(70.5), height: zoom(18.4)) }

    init(_ story: Story, width: CGFloat, scale: CGFloat, zoom: Zoom, now: Int, lead: Bool = false) {
        self.story = story
        self.zoom = zoom
        id = story.id
        label = [story.isPinned && !lead ? "Pinned" : nil, story.title, story.domain, "by \(story.author.name)",
                 story.author.isModerator ? "moderator" : nil, Self.age(from: story.time, to: now), story.community,
                 "\(story.score) points", "\(story.commentCount) comments"].compactMap(\.self).joined(separator: ", ")
        isPinned = story.isPinned && !lead
        score = String(story.score)
        comments = String(story.commentCount)
        avatar = story.author.avatar.map { "avatar\($0.hashValue)" }
        portrait = story.author.avatar.map { ($0, PixelArt.avatar($0, size: zoom.icon(30), scale: scale)) }
        let room = width - left - (zoom.isStacked ? 14 : zoom.icon(zoom.isWide ? lead ? 114 : 134 : lead ? 80 : 90))
        let bottom = title(story, room: room, size: zoom(zoom.isWide ? lead ? 20 : 16 : lead ? 17 : 15), top: lead ? 20 : 10)
        var end = meta(story, top: bottom + 5, room: room, now: now)
        if zoom.isStacked {
            footer = end + zoom.icon(22)
            end += zoom.icon(40)
        }
        height = lead ? max(end, zoom.icon(90)) + 10 : 21 + max(zoom.icon(70), end - 10)
    }

    private mutating func title(_ story: Story, room: CGFloat, size: CGFloat, top: CGFloat) -> CGFloat {
        let font = Fonts.font(.semibold, size), small = Fonts.font(.regular, zoom(11.5))
        let kern = Self.titleTracking * size
        let step = (size * 1.35 * 100).rounded() / 100
        let string = NSMutableAttributedString(string: story.title, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTKernAttributeName as String): kern])
        let split = string.length
        if let domain = story.domain {
            string.append(NSAttributedString(string: " ", attributes: [.init(kCTFontAttributeName as String): font, .init(kCTKernAttributeName as String): 2]))
            string.append(NSAttributedString(string: domain, attributes: [.init(kCTFontAttributeName as String): small]))
        }
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var start = 0, top = top, indent: CGFloat = isPinned ? badgeSize.width + 6.6 : 0
        if indent > 0, room - indent < zoom(80) {
            top += zoom(21.4) + 4
            indent = 0
        }
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(room - indent)))
            let line = NSRange(location: start, length: count)
            let baseline = top + (!zoom.isWide && size == zoom(15) ? zoom(1.28) : (step - CTFontGetAscent(font) - CTFontGetDescent(font)) / 2) + CTFontGetAscent(font)
            let heading = NSIntersectionRange(line, NSRange(location: 0, length: split))
            if heading.length > 0 {
                texts.append(Text(string: string.mutableString.substring(with: heading), x: left + indent, baseline: baseline, role: .semibold, size: size, tone: .ink))
            }
            let site = NSIntersectionRange(line, NSRange(location: split + 1, length: max(0, string.length - split - 1)))
            if site.length > 0 {
                let before = NSRange(location: start, length: site.location - start)
                let offset = CTLineGetTypographicBounds(CTTypesetterCreateLine(typesetter, CFRange(location: before.location, length: before.length)), nil, nil, nil)
                let x = before.length > 0 ? CGFloat(offset) : 0
                texts.append(Text(string: string.mutableString.substring(with: site), x: left + indent + x, baseline: baseline, role: .regular, size: zoom(11.5), tone: .muted))
            }
            start += count
            top += isPinned && indent > 0 ? zoom(21.4) : step
            indent = 0
        }
        return top
    }

    private mutating func meta(_ story: Story, top: CGFloat, room: CGFloat, now: Int) -> CGFloat {
        let side = zoom.icon(30), line = max(side, zoom(21.2)), left = left
        avatarCenter = CGPoint(x: left + side / 2, y: top + line / 2)
        var x = left + side + 6, baseline = top + line / 2 + zoom(4.25), bottom = top + line

        func fit(_ width: CGFloat) {
            if x + width > left + room, x > left {
                x = left
                baseline = bottom + zoom(17.4)
                bottom += zoom(21.2)
            }
        }

        @discardableResult func add(_ string: String, _ role: FontRole, _ size: CGFloat, _ tone: Tone) -> CGRect {
            let size = zoom(size), string = Fonts.fit(string, role, size, in: room), width = Fonts.width(string, role, size)
            fit(width)
            texts.append(Text(string: string, x: x, baseline: baseline, role: role, size: size, tone: tone))
            defer { x += width + 5 }
            return CGRect(x: x - 4, y: baseline - zoom(15), width: width + 8, height: zoom(21.2))
        }

        let name = add(story.author.name, .medium, 12, .muted)
        if story.author.isModerator {
            fit(zoom(28.8))
            let badge = CGRect(x: x + 1, y: baseline - zoom(11.75), width: zoom(27.8), height: zoom(15))
            moderator = badge
            texts.append(Text(string: "MOD", x: badge.minX + zoom(4.4), baseline: badge.midY + zoom(3.6), role: .monoBold, size: zoom(10), tone: .paper))
            x = badge.maxX + 5
        }
        if !story.author.isAnonymous { author = CGRect(x: left - 4, y: top, width: side + 8, height: line).union(name).union(moderator?.insetBy(dx: -4, dy: 0) ?? name) }
        add("·", .regular, 12, .muted)
        add(Self.age(from: story.time, to: now), .regular, 12, .muted)
        if let community = story.community {
            add("·", .regular, 12, .muted)
            tag = add("/" + community, .mono, 11, .active)
        }
        if story.isEdited { add("edited", .regular, 12, .muted) }
        if story.canEdit { edit = add("Edit story", .regular, 12, .muted) }
        if story.canAnonymize { anonymize = add("Remove my name", .regular, 12, .muted) }
        if story.canDelete { delete = add("Delete", .regular, 12, .muted) }
        switch story.report {
        case .open: report = add("Report", .regular, 12, .muted)
        case .sent: report = add("Reported", .regular, 12, .muted)
        case nil: break
        }
        return bottom
    }

    static func age(from time: Int, to now: Int) -> String {
        switch now - time {
        case ..<60: "just now"
        case let s where s < 3600: "\(s / 60)m ago"
        case let s where s < 86400: "\(s / 3600)h ago"
        case let s where s < 604_800: "\(s / 86400)d ago"
        default: day(time)
        }
    }

    static func day(_ time: Int) -> String {
        Date(timeIntervalSince1970: Double(time)).formatted(
            Date.VerbatimFormatStyle(format: "\(day: .defaultDigits) \(month: .abbreviated) \(year: .defaultDigits)",
                                     locale: Locale(identifier: "en_US"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
    }
}
