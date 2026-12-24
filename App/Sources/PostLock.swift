#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ZeroKitCore

/// The wait before another post, which locks only the buttons that publish. Nothing is sent again on its own.
final class PostLock {
    /// Room for the longest wait, so the seconds pass without a new layout.
    struct Room {
        let size, line, height: CGFloat
        let isSplit: Bool
    }

    private static let lead = "You can post again in"
    private var left: String?
    var isOn: Bool { left != nil }
    /// The wait began or ended, which moves what is below.
    var changed: () -> Void = {}
    var ticked: () -> Void = {}
    private var ticking: Task<Void, Never>?

    private var text: String { left.map { Self.lead + " " + $0 } ?? "" }

    func start(_ seconds: Int) {
        let end = ContinuousClock.now + .seconds(seconds)
        ticking?.cancel()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                let left = Int(((end - .now) / .seconds(1)).rounded(.up))
                self?.show(left)
                guard left > 0, self != nil else { return }
                try? await Task.sleep(until: end - .seconds(left - 1), clock: .continuous)
            }
        }
        show(seconds)
        if isOn { UIAccessibility.post(notification: .announcement, argument: text) }
    }

    func stop() {
        ticking?.cancel()
        left = nil
    }

    private func show(_ seconds: Int) {
        let fresh = seconds > 0 ? "\(seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) sec" : seconds == 1 ? "1 second" : "\(seconds) seconds")." : nil, wasOn = isOn
        guard fresh != left else { return }
        left = fresh
        if isOn == wasOn { ticked() } else { changed() }
    }

    func room(_ width: CGFloat, _ size: CGFloat) -> Room {
        let lead = Fonts.width(Self.lead + " ", .digits, size), size = size * min(1, width / lead), line = size * 1.5
        let isSplit = lead + Fonts.width("59 min 59 sec.", .digits, size) > width
        return Room(size: size, line: line, height: isSplit ? line * 2 : line, isSplit: isSplit)
    }

    func draw(_ pen: Pen, _ id: String, x: CGFloat, y: CGFloat, width: CGFloat, _ room: Room) {
        guard let left else { return }
        if room.isSplit {
            pen.text(Self.lead, x: x, middle: y + room.line / 2, .digits, room.size, pen.theme.active)
            pen.text(left, x: x, middle: y + room.line * 1.5, .digits, room.size, pen.theme.active)
        } else {
            pen.text(text, x: x, middle: y + room.line / 2, .digits, room.size, pen.theme.active)
        }
        pen.hit(id, CGRect(x: x, y: y, width: width, height: room.height), role: .staticText, label: text, z: 2, isInteractive: false)
    }

    isolated deinit { ticking?.cancel() }
}
