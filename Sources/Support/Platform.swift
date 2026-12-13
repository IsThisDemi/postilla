import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#endif

extension PlatformFont {
    static func editorFont(size: CGFloat = 14) -> PlatformFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// Shows or hides the file sidebar. On iPad the inspector hides the system
/// button, so the document toolbar adds its own.
private struct ToggleSidebarKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var toggleSidebar: (() -> Void)? {
        get { self[ToggleSidebarKey.self] }
        set { self[ToggleSidebarKey.self] = newValue }
    }
}
