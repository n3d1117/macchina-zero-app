import MZCore
import UIKit
import ZeroKitCore

extension Theme {
    func color(_ tone: StoryRow.Tone) -> Color {
        switch tone {
        case .ink: ink
        case .muted: muted
        case .active: active
        case .paper: paper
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

    func commentHead(_ row: CommentLayout, top: CGFloat, collapsed: Bool = false) {
        let zoom = row.zoom, center = row.rowX + zoom.icon(18)
        if collapsed {
            centered(row.score, x: center, middle: top + row.avatarCenter.y, zoom.icon(12), theme.muted)
        } else {
            votes(row.score, zoom, x: center, top: top + zoom.icon(10), step: 21)
        }
        ink(row.heading, dy: top)
        if let avatar = row.avatar { image(avatar, zoom.icon(30), at: CGPoint(x: row.avatarCenter.x, y: top + row.avatarCenter.y)) }
    }

    func commentFooter(_ row: CommentLayout, top: CGFloat, share: Bool) {
        let zoom = row.zoom
        for badge in row.reactions {
            image(badge.icon, zoom.icon(16), at: CGPoint(x: badge.x + zoom.icon(8), y: top + badge.middle))
            text(badge.count, x: badge.x + zoom.icon(19), middle: top + badge.middle, .monoMedium, zoom.icon(12), theme.muted)
        }
        let middle = top + row.reactionsHeight + zoom.icon(16.5)
        var reply = row.contentX + zoom.icon(74)
        icon(.save, zoom.icon(16), at: CGPoint(x: row.contentX + zoom.icon(12), y: middle), theme.muted, opacity: 0.78)
        if share {
            icon(.share, zoom.icon(16), at: CGPoint(x: row.contentX + zoom.icon(39.4), y: middle), theme.muted, opacity: 0.78)
        } else {
            reply -= zoom.icon(30)
        }
        icon(.bubble, zoom.icon(16), at: CGPoint(x: reply, y: middle), theme.muted)
        text("Reply", x: reply + zoom.icon(13.3), middle: middle, .regular, zoom.icon(13), theme.muted)
    }
}
