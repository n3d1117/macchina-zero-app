#if os(iOS)
import UIKit

/// UIKit presents the keyboard a turn of the run loop after the focus, over frames already in motion.
/// Presenting it in the turn that asks for it lets it move together with what the app draws.
enum Keyboard {
    static func show(for field: UITextField) {
        field.becomeFirstResponder()
        flush(field.window?.windowScene)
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
#endif
