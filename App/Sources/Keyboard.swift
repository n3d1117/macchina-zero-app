import UIKit

/// UIKit builds the whole keyboard on the main thread at the first focus, and presents it a turn of the run loop later, over frames already in motion.
/// Building it at launch, and presenting it in the turn that asks for it, lets it move together with what the app draws.
enum Keyboard {
    private static var isReady = false
    private static var concealed: [UIWindow] = []

    static func preload(in window: UIWindow) {
        guard !isReady, !UIAccessibility.isVoiceOverRunning else { return }
        Task.detached(priority: .userInitiated) {
            // Only a misspelled word reaches the keyboard's daemon, which would otherwise start on the main thread.
            _ = await UITextChecker().rangeOfMisspelledWord(in: "helo wrld", range: NSRange(location: 0, length: 9), startingAt: 0, wrap: false, language: "en_US")
            await build(in: window)
        }
    }

    /// The suggestion bar is only built for a keyboard that stays up, so this one does for a moment, unseen.
    private static func build(in window: UIWindow) async {
        guard !isReady, let scene = window.windowScene else { return }
        let field = SearchField()
        field.alpha = 0
        window.addSubview(field)
        UIView.performWithoutAnimation { show(for: field) }
        concealed = overlays(of: scene)
        concealed.forEach { $0.layer.opacity = 0 }
        if !concealed.isEmpty { try? await Task.sleep(for: .seconds(0.1)) }
        UIView.performWithoutAnimation {
            field.resignFirstResponder()
            flush(scene)
        }
        field.removeFromSuperview()
        reveal()
    }

    static func show(for field: UITextField) {
        isReady = true
        reveal()
        field.becomeFirstResponder()
        flush(field.window?.windowScene)
    }

    private static func reveal() {
        concealed.forEach { $0.layer.opacity = 1 }
        concealed = []
    }

    private static func overlays(of scene: UIWindowScene) -> [UIWindow] {
        let all = NSSelectorFromString("_allWindows")
        guard scene.responds(to: all), let windows = scene.perform(all)?.takeUnretainedValue() as? [UIWindow] else { return [] }
        return windows.filter { ["UITextEffectsWindow", "UIRemoteKeyboardWindow"].contains(NSStringFromClass(type(of: $0))) }
    }

    /// UIKit files the presentation under the scene's keyboard delegate, and runs it from there on its own a little later.
    private static func flush(_ scene: UIWindowScene?) {
        let shared = NSSelectorFromString("sharedInstance"), delegate = NSSelectorFromString("keyboardSceneDelegate"), flush = NSSelectorFromString("flushDelayedTasksForKey:")
        guard let type = NSClassFromString("UIPeripheralHost") as? NSObject.Type, type.responds(to: shared),
              let host = type.perform(shared)?.takeUnretainedValue() as? NSObject, host.responds(to: flush),
              let scene, scene.responds(to: delegate), let key = scene.perform(delegate)?.toOpaque() else { return }
        host.perform(flush, with: NSValue(pointer: key))
    }
}
