import SwiftUI

/// Issue to underline in the editor.
struct EditorIssue: Equatable {
    let range: NSRange
    let isError: Bool
    let message: String
}

/// Editor colors, inspired by the VS Code light/dark themes.
enum SyntaxTheme {
    struct Style {
        var color: PlatformColor?
        var bold = false
        var italic = false
        var underline = false
    }

    static func style(for category: TypstSyntax.Category) -> Style {
        switch category {
        case .comment: Style(color: .dynamic(0x6A737D, 0x6A9955), italic: true)
        case .punctuation, .mathGroupingParens: Style(color: .dynamic(0x6E7781, 0x9DA5B4))
        case .escape: Style(color: .dynamic(0x1F7A8C, 0xD7BA7D))
        case .strong: Style(bold: true)
        case .emph: Style(italic: true)
        case .link: Style(color: .dynamic(0x0969DA, 0x4FA6FF), underline: true)
        case .raw: Style(color: .dynamic(0x953800, 0xCE9178))
        case .label, .ref: Style(color: .dynamic(0x116329, 0x4EC9B0))
        case .heading: Style(color: .dynamic(0x0550AE, 0x569CD6), bold: true)
        case .listMarker: Style(color: .dynamic(0xBC4C00, 0xD7BA7D), bold: true)
        case .listTerm: Style(bold: true)
        case .math: Style(color: .dynamic(0x0E6E6E, 0x4EC9B0))
        case .mathDelimiter, .mathOperator: Style(color: .dynamic(0x8250DF, 0xC586C0))
        case .keyword: Style(color: .dynamic(0xA626A4, 0xC586C0), bold: true)
        case .operator: Style(color: .dynamic(0x57606A, 0xD4D4D4))
        case .number: Style(color: .dynamic(0x0550AE, 0xB5CEA8))
        case .string: Style(color: .dynamic(0x0A3069, 0xCE9178))
        case .function: Style(color: .dynamic(0x8250DF, 0xDCDCAA))
        case .interpolated: Style(color: .dynamic(0x953800, 0x9CDCFE))
        case .error: Style()
        }
    }

    /// Applies colors and underlines to the editor text (without changing it).
    static func apply(to storage: NSTextStorage, spans: [TypstSyntax.Span], issues: [EditorIssue], font: PlatformFont) {
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: PlatformColor.editorText], range: full)
        let bold = font.with(bold: true, italic: false)
        let italic = font.with(bold: false, italic: true)
        let boldItalic = font.with(bold: true, italic: true)
        for span in spans {
            let range = NSIntersectionRange(span.range, full)
            guard range.length > 0 else { continue }
            let style = style(for: span.category)
            if let color = style.color { storage.addAttribute(.foregroundColor, value: color, range: range) }
            if style.bold || style.italic {
                // Bold and italic combine (for example *_text_*).
                storage.enumerateAttribute(.font, in: range) { value, sub, _ in
                    let current = value as? PlatformFont ?? font
                    let wasBold = current == bold || current == boldItalic
                    let wasItalic = current == italic || current == boldItalic
                    let b = wasBold || style.bold, i = wasItalic || style.italic
                    storage.addAttribute(.font, value: b && i ? boldItalic : b ? bold : italic, range: sub)
                }
            }
            if style.underline { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
        for issue in issues {
            var range = NSIntersectionRange(issue.range, full)
            // Error on an empty spot (for example at the end of a line): highlight the previous character.
            if range.length == 0 {
                guard issue.range.location <= full.length, full.length > 0 else { continue }
                range = NSRange(location: max(0, min(issue.range.location, full.length) - 1), length: 1)
            }
            let color: PlatformColor = issue.isError ? .systemRed : .systemOrange
            storage.addAttributes([
                .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                .underlineColor: color,
                .backgroundColor: color.withAlphaComponent(0.14),
            ], range: range)
        }
        storage.endEditing()
    }
}

extension PlatformColor {
    static var editorText: PlatformColor { .dynamic(0x1F2328, 0xD4D4D4) }

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> PlatformColor {
        func make(_ hex: UInt32) -> PlatformColor {
            PlatformColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                          blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        #if os(macOS)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? make(dark) : make(light) }
        #else
        return UIColor { $0.userInterfaceStyle == .dark ? make(dark) : make(light) }
        #endif
    }
}

extension PlatformFont {
    func with(bold: Bool, italic: Bool) -> PlatformFont {
        let base = PlatformFont.monospacedSystemFont(ofSize: pointSize, weight: bold ? .bold : .regular)
        guard italic else { return base }
        #if os(macOS)
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: pointSize) ?? base
        #else
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic)) else { return base }
        return UIFont(descriptor: descriptor, size: pointSize)
        #endif
    }
}
