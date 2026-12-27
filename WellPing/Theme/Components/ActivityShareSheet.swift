import SwiftUI
import UIKit

/// Presents the system share sheet for one or more items (typically a file URL).
///
/// Prefer this over nesting a `ShareLink` inside a sheet: that pattern often
/// shows an empty card on iOS, because `ShareLink` is itself a button that
/// expects to present — not content to be presented.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onComplete?()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// A file URL that can drive `.sheet(item:)`.
struct ShareableFile: Identifiable {
    let id = UUID()
    let url: URL
}
