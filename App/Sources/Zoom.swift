#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How a page is measured: the text size, and the width that picks between the site's phone and desktop layouts.
nonisolated struct Zoom: Equatable, Sendable {
    let text: CGFloat
    let width: CGFloat

    init(text: CGFloat, width: CGFloat = 0) { (self.text, self.width) = (text, width) }
    #if os(iOS)
    init(_ traits: UITraitCollection, width: CGFloat = 0) { self.init(text: UIFontMetrics.default.scaledValue(for: 100, compatibleWith: traits) / 100, width: width) }
    #else
    init(_ traits: UITraitCollection, width: CGFloat = 0) { self.init(text: traits.text, width: width) }
    #endif

    var isStacked: Bool { text > 1.5 }
    var isWide: Bool { width > 690 && !isStacked }
    /// Where a page's text starts, and how wide it runs.
    var gutter: CGFloat { isWide ? 34 : 14 }
    func column(_ width: CGFloat) -> CGFloat { isWide ? min(width - 2 * gutter, 692 * max(1, text)) : width - 2 * gutter }
    /// The space beside a row or a bar that spans the page.
    var edge: CGFloat { isWide ? 25 : 14 }
    /// The site's 76 characters.
    func measure(_ room: CGFloat) -> CGFloat { isWide ? min(room, self(680)) : room }

    func callAsFunction(_ value: CGFloat) -> CGFloat { (value * text * 10).rounded() / 10 }
    func icon(_ value: CGFloat) -> CGFloat { value * min(max(text, 1), 1.3) }
    func bar(_ value: CGFloat) -> CGFloat { value * min(text, 1.7) }
}

#if os(iOS)
/// Names the Mac shares, where AppKit has its own way to do the same.
typealias PlainView = UIView
typealias ModalView = UIView

extension UIView {
    var hasFocus: Bool { isFirstResponder }
    /// Where dialogs over the whole window go.
    var topmost: UIView { window ?? self }
    func resize(_ size: CGSize) { bounds.size = size }
    func name(_ name: String?) { accessibilityLabel = name }
    func identify(_ id: String) { accessibilityIdentifier = id }
    @discardableResult func focus() -> Bool { becomeFirstResponder() }
    @discardableResult func unfocus() -> Bool { resignFirstResponder() }
}

extension UIView.AutoresizingMask { static let fills: Self = [.flexibleWidth, .flexibleHeight] }

extension UIScrollView {
    /// What hosted views scroll with, and `contentOffset` is measured in.
    var space: UIView { self }
}
#endif
