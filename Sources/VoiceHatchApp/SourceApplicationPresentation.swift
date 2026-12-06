import AppKit
import Foundation

/// Captures the display name and icon together before the widget is shown.
/// Only the returned name is used for prompt selection.
@MainActor
final class SourceApplicationPresentation {
    private(set) var icon: NSImage?

    func captureName() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            icon = nil
            return nil
        }
        icon = app.icon
        return app.localizedName
    }
}
