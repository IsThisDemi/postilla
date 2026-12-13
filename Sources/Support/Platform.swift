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
