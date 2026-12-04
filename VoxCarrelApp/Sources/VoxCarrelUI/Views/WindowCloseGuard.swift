import AppKit
import SwiftUI
import VoxCarrelAppCore

/// Puts the model's question before the library window closes with edits not saved:
/// Save, Discard or Cancel, as on quitting. Without it the window closed in silence and
/// the app went on running with the edits held where nobody could see them.
struct WindowCloseGuard: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> GuardView { GuardView(model: model) }
    func updateNSView(_ view: GuardView, context: Context) {}

    /// Sits in the window to learn which window it is.
    final class GuardView: NSView {
        private let model: AppModel
        private var keeper: Keeper?

        init(model: AppModel) {
            self.model = model
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            // Leaving a window: its own delegate is given back, since ours goes with this view.
            if let window, let keeper, window.delegate === keeper { window.delegate = keeper.inner }
            keeper = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !(window.delegate is Keeper) else { return }
            let keeper = Keeper(model: model, inner: window.delegate)
            self.keeper = keeper
            window.delegate = keeper
        }
    }

    /// Stands in front of the window's own delegate. It answers whether the window may
    /// close, and passes everything else on untouched.
    final class Keeper: NSObject, NSWindowDelegate {
        private let model: AppModel
        private(set) weak var inner: NSWindowDelegate?

        init(model: AppModel, inner: NSWindowDelegate?) {
            self.model = model
            self.inner = inner
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if let inner, inner.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))),
               inner.windowShouldClose?(sender) == false {
                return false
            }
            return model.requestCloseWindow { [weak sender] in sender?.close() }
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (inner?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { inner }
    }
}
