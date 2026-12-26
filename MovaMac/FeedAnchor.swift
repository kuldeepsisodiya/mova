import AppKit
import SwiftUI

/// Reports the size of the iPhone preview in the main window, so the Mova Feed window that OBS
/// captures can match it.
struct FeedAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) { view.report() }

    final class AnchorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { FeedWindowController.shared.anchor = self }
            report()
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            report()
        }

        /// After this layout pass, when the views around it are in place too.
        func report() {
            DispatchQueue.main.async { FeedWindowController.shared.refresh() }
        }
    }
}
