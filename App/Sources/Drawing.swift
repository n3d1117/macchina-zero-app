import MZCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

extension Theme {
    func color(_ tone: StoryRow.Tone) -> Color {
        switch tone {
        case .ink: ink
        case .muted: muted
        case .active: active
        case .paper: paper
        case .voted: voted
        case .night: Theme.night
        case .gain: paper == Theme.light.paper ? Color(0x137053) : Theme.mint
        case .string: paper == Theme.light.paper ? Color(0x11694d) : Color(0x82d7b2)
        }
    }
}

extension Pen {
    func ink(_ ink: Ink, dy: CGFloat, shifts: [CGFloat] = []) {
        let high = ctx.viewportPt.height
        for box in ink.boxes where box.rect.maxY + dy > 0 && box.rect.minY + dy < high {
            let color = switch box.fill {
            case .tint: theme.tint
            case .border: theme.border
            case .active: theme.active
            case .line: theme.line
            case .highlight: theme.highlight
            case .sun: Theme.sun
            case .paper: theme.paper
            }
            let rect = box.rect.offsetBy(dx: 0, dy: dy)
            if box.round {
                ctx.addRect(rect, radiusPt: Float(rect.width / 2), fill: .zero, border: color, borderWidthPt: 1, opacity: alpha, clipPt: clip)
            } else {
                fill(rect, color)
            }
        }
        for (n, text) in ink.texts.enumerated() where text.baseline + dy > -40 && text.baseline + dy < high + 40 {
            var pen = self, x = text.x
            if let k = ink.codes.firstIndex(where: { $0.texts.contains(n) }) {
                let box = ink.codes[k].rect.offsetBy(dx: 0, dy: dy)
                pen.clip = clip.map { $0.intersection(box) } ?? box
                x -= k < shifts.count ? shifts[k] : 0
            }
            pen.text(text.string, x: x, baseline: dy + text.baseline, text.role, text.size, theme.color(text.tone))
        }
    }

    /// Tab labels that brighten with a fractional selection, like the toolbar's. Only the settled tab is bold.
    func tabs(_ tabs: [(title: String, x: CGFloat, middle: CGFloat)], _ role: FontRole, _ size: CGFloat, current: Int?, selected: CGFloat) {
        for (n, tab) in tabs.enumerated() {
            let lit = Float(max(0, 1 - abs(selected - CGFloat(n))))
            text(tab.title, x: tab.x, middle: tab.middle, n == current ? role : .regular, size, theme.active + (theme.ink - theme.active) * lit)
        }
    }

    func commentHead(_ row: CommentLayout, top: CGFloat, collapsed: Bool = false, id: String? = nil) {
        let zoom = row.zoom, center = row.rowX + zoom.icon(18), ballot = row.comment.ballot
        if collapsed {
            centered(row.score, x: center, middle: top + row.avatarCenter.y, zoom.icon(12), ballot.mark == .up ? theme.voted : ballot.mark == .down ? theme.active : theme.muted)
        } else {
            votes(row.score, ballot, zoom, x: center, top: top + zoom.icon(10), step: 21, id: row.live ? id : nil)
        }
        ink(row.heading, dy: top)
        if let avatar = row.avatar { image(avatar, zoom.icon(30), at: CGPoint(x: row.avatarCenter.x, y: top + row.avatarCenter.y)) }
    }

    func commentFooter(_ row: CommentLayout, top: CGFloat, share: Bool, picking: Bool = false, id: String? = nil) {
        let zoom = row.zoom, line = zoom.icon(26)
        for (n, badge) in row.reactions.enumerated() {
            image(badge.icon, zoom.icon(16), at: CGPoint(x: badge.x + zoom.icon(8), y: top + badge.middle))
            text(badge.count, x: badge.x + zoom.icon(19), middle: top + badge.middle, .monoMedium, zoom.icon(12), badge.mine ? theme.active : theme.muted)
            let rect = CGRect(x: badge.x, y: top + badge.middle - line / 2, width: width(badge, zoom), height: line)
            if badge.mine { fill(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2), theme.active) }
            if let id { hit("badge.\(id).\(n)", rect.insetBy(dx: -3, dy: 0), role: .staticText, label: tip(badge), z: 3, highlights: false) }
        }
        if let react = row.react {
            let rect = react.offsetBy(dx: 0, dy: top), color = picking ? theme.active : theme.muted
            if row.reactions.isEmpty {
                icon(.react, zoom.icon(16), at: CGPoint(x: rect.minX + zoom.icon(8), y: rect.midY), color)
                text("React", x: rect.minX + zoom.icon(21), middle: rect.midY, .regular, zoom.icon(13), color)
            } else {
                icon(.reactMore, zoom.icon(16), at: CGPoint(x: rect.midX, y: rect.midY), color)
            }
            if let id {
                let mine = row.comment.mine.map { " · You chose \($0.title)" } ?? ""
                hit("react.\(id)", rect.insetBy(dx: -4, dy: 0), label: "React" + mine, value: picking ? "expanded" : nil, z: 3, radius: 4)
            }
        }
        let middle = top + row.reactionsHeight + zoom.icon(16.5)
        var reply = row.contentX + zoom.icon(74)
        bookmark(row.comment.isSaved, zoom.icon(16), at: CGPoint(x: row.contentX + zoom.icon(12), y: middle), width: zoom.icon(27), height: zoom.icon(33), id: id)
        if share {
            self.share(zoom.icon(16), at: CGPoint(x: row.contentX + zoom.icon(39.4), y: middle), width: zoom.icon(27), height: zoom.icon(33), id: id)
        } else {
            reply -= zoom.icon(30)
        }
        if let report = row.comment.report {
            let room = row.right - row.contentX, isSent = report == .sent, title = isSent ? "Reported" : "Report"
            let size = zoom.icon(room <= 265 ? 12 : 13), gap = zoom.icon(min(max(4, room / 4 - 61), 14)), x = reply - zoom.icon(22) + gap, wide = ctx.atlas.measureWidth(text: title, role: .regular, sizePt: size)
            text(title, x: x, middle: middle, .regular, size, isSent ? theme.active : theme.muted)
            if let id {
                hit("report.\(id)", CGRect(x: x - gap / 2, y: middle - zoom.icon(16.5), width: wide + gap, height: zoom.icon(33)), role: isSent ? .staticText : .button, label: title, z: 3, isInteractive: !isSent, radius: 4)
            }
            reply = x + wide + gap + zoom.icon(8)
        }
        guard row.comment.canReply else { return }
        icon(.bubble, zoom.icon(16), at: CGPoint(x: reply, y: middle), theme.muted)
        text("Reply", x: reply + zoom.icon(13.3), middle: middle, .regular, zoom.icon(13), theme.muted)
        if let id {
            let width = zoom.icon(24) + ctx.atlas.measureWidth(text: "Reply", role: .regular, sizePt: zoom.icon(13))
            hit("reply.\(id)", CGRect(x: reply - zoom.icon(11), y: middle - zoom.icon(16.5), width: width + zoom.icon(4), height: zoom.icon(33)), label: "Reply", z: 3, radius: 4)
        }
    }

    /// The author's links and the report in a post's byline.
    func changes(_ id: String, edit: CGRect?, anonymize: CGRect?, delete: CGRect?, report: CGRect? = nil, isStory: Bool, canReport: Bool = false, dy: CGFloat) {
        if let edit { hit("edit.\(id)", edit.offsetBy(dx: 0, dy: dy), label: isStory ? "Edit story" : "Edit", z: 1, radius: 4) }
        if let anonymize { hit("anonymize.\(id)", anonymize.offsetBy(dx: 0, dy: dy), label: "Remove my name", z: 1, radius: 4) }
        if let delete { hit("delete.\(id)", delete.offsetBy(dx: 0, dy: dy), label: "Delete", z: 1, radius: 4) }
        if let report { hit("report.\(id)", report.offsetBy(dx: 0, dy: dy), role: canReport ? .button : .staticText, label: canReport ? "Report" : "Reported", z: 1, isInteractive: canReport, radius: 4) }
    }

    func bookmark(_ isSaved: Bool, _ size: CGFloat, at center: CGPoint, width: CGFloat, height: CGFloat, id: String?) {
        icon(isSaved ? .saved : .save, size, at: center, isSaved ? theme.active : theme.muted, opacity: isSaved ? 1 : 0.78)
        guard let id else { return }
        let label = if case .guest = Session.shared.state { "Log in to save" } else { isSaved ? "Remove bookmark" : "Save" }
        hit("save.\(id)", CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height), label: label, z: 3, radius: 4)
    }

    func share(_ size: CGFloat, at center: CGPoint, width: CGFloat, height: CGFloat, id: String?) {
        icon(.share, size, at: center, theme.muted, opacity: 0.78)
        if let id { hit("share.\(id)", CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height), label: "Share", z: 3, radius: 4) }
    }

    private func width(_ badge: CommentLayout.Badge, _ zoom: Zoom) -> CGFloat {
        zoom.icon(19) + ctx.atlas.measureWidth(text: badge.count, role: .monoMedium, sizePt: zoom.icon(12))
    }

    private func tip(_ badge: CommentLayout.Badge) -> String { (ReactionKind(rawValue: badge.icon)?.title ?? "") + (badge.mine ? " · yours" : "") }

    /// The site's `data-tip` over a reaction count, centered above it, or from its left edge for the first one.
    func reactionTip(_ row: CommentLayout, _ n: Int, reactionsTop: CGFloat) {
        guard n < row.reactions.count else { return }
        var pen = self
        pen.layer = .overlay
        let zoom = row.zoom, badge = row.reactions[n], text = tip(badge), size = zoom(13)
        let w = ctx.atlas.measureWidth(text: text, role: .mono, sizePt: size) + 18, h = size * 1.35 + 10
        let x = n == 0 ? badge.x : badge.x + width(badge, zoom) / 2 - w / 2
        let box = CGRect(x: min(max(8, x), row.right - w), y: reactionsTop + badge.middle - zoom.icon(13) - 4 - h, width: w, height: h)
        pen.fill(box.offsetBy(dx: 2, dy: 2), theme.active)
        pen.fill(box, Theme.night)
        pen.text(text, x: box.minX + 9, middle: box.midY, .mono, size, Color(0xffffff))
    }

    /// The site's reaction panel: three across on a phone, above the row unless there is no room.
    func reactionPicker(_ row: CommentLayout, reactionsTop: CGFloat, ceiling: CGFloat, id: String, choosing: ReactionKind? = nil) {
        guard let react = row.react else { return }
        var pen = self
        pen.layer = .overlay
        let zoom = row.zoom, width = min(zoom(225), row.right - row.contentX), cellWidth = (width - 10) / 3
        let label = zoom(12), cellHeight = 6 + zoom.icon(32) + 4 + label * 1.3 + 6, height = cellHeight * 2 + 10
        let above = reactionsTop + react.minY - height
        let panel = CGRect(x: row.contentX, y: above >= ceiling ? above : reactionsTop + react.maxY, width: width, height: height)
        pen.fill(panel.offsetBy(dx: 3, dy: 3), theme.active)
        pen.fill(panel, theme.border)
        pen.fill(panel.insetBy(dx: 1, dy: 1), theme.paper)
        pen.hit("picker.\(id)", panel, role: .staticText, label: "Comment reactions", z: 9, highlights: false)
        let counts = Dictionary(row.comment.reactions.map { ($0.kind, $0.count) }, uniquingKeysWith: { $1 })
        for (n, kind) in ReactionKind.allCases.enumerated() {
            let cell = CGRect(x: panel.minX + 5 + CGFloat(n % 3) * cellWidth, y: panel.minY + 5 + CGFloat(n / 3) * cellHeight, width: cellWidth, height: cellHeight)
            let selected = row.comment.mine == kind, count = counts[kind] ?? 0, lit = selected || choosing == kind
            if lit { pen.fill(cell, theme.tint) }
            if selected {
                pen.fill(CGRect(x: cell.minX, y: cell.maxY - 3, width: cell.width, height: 3), theme.active)
            }
            pen.image(kind.rawValue, zoom.icon(32), at: CGPoint(x: cell.midX, y: cell.minY + 6 + zoom.icon(16)))
            let role: FontRole = selected ? .semibold : .regular, w = ctx.atlas.measureWidth(text: kind.title, role: role, sizePt: label)
            pen.text(kind.title, x: cell.midX - w / 2, middle: cell.maxY - 6 - label * 0.65, role, label, lit ? theme.active : theme.ink)
            if count > 0 {
                let text = String(count), tw = ctx.atlas.measureWidth(text: text, role: .monoMedium, sizePt: label)
                let badge = CGRect(x: cell.maxX - 2 - tw - 6, y: cell.minY + 2, width: tw + 6, height: label + 4)
                pen.fill(badge, Theme.night)
                pen.text(text, x: badge.minX + 3, middle: badge.midY, .monoMedium, label, Color(0xffffff))
            }
            pen.hit("pick.\(id).\(kind.rawValue)", cell, label: selected ? "Remove \(kind.title)" : kind.title, value: count > 0 ? String(count) : nil,
                    z: 10, radius: 0, isSelected: selected)
        }
    }
}
