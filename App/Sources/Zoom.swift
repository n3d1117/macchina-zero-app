import UIKit

nonisolated struct Zoom: Equatable, Sendable {
    let text: CGFloat

    init(text: CGFloat) { self.text = text }
    init(_ traits: UITraitCollection) { text = UIFontMetrics.default.scaledValue(for: 100, compatibleWith: traits) / 100 }

    var isStacked: Bool { text > 1.5 }

    func callAsFunction(_ value: CGFloat) -> CGFloat { (value * text * 10).rounded() / 10 }
    func icon(_ value: CGFloat) -> CGFloat { value * min(max(text, 1), 1.3) }
    func bar(_ value: CGFloat) -> CGFloat { value * min(text, 1.7) }
}
