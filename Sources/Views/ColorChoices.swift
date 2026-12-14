import SwiftUI

/// The highlight colors as dots, the recently used custom ones included,
/// followed by the system color picker for any other color.
struct HighlightColorDots: View {
    let selected: HighlightColor?
    var size: CGFloat = 24
    let onPick: (HighlightColor) -> Void
    @AppStorage("customColors") private var recent = ""

    var body: some View {
        HStack(spacing: size * 0.42) {
            ForEach(HighlightColor.palette(recent: recent)) { color in
                Button { onPick(color) } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: size, height: size)
                        .overlay(Circle().strokeBorder(.primary.opacity(selected == color ? 0.75 : 0), lineWidth: 2.5))
                }
                .buttonStyle(.plain)
                .help(color.label)
                .accessibilityLabel(color.label)
                .accessibilityAddTraits(selected == color ? .isSelected : [])
            }
            CustomColorWell(current: selected?.color ?? .purple, size: size) { color in
                let chosen = HighlightColor(picked: color)
                recent = HighlightColor.remembering(chosen, in: recent)
                onPick(chosen)
            }
        }
    }
}

/// A rainbow dot that opens the system color picker. The pickers report
/// every color they pass through while dragging: the color is reported once
/// it stays put for a moment.
struct CustomColorWell: View {
    let current: Color
    var size: CGFloat = 22
    let onPick: (Color) -> Void
    @State private var picking: Color?
    @State private var commit: Task<Void, Never>?

    var body: some View {
        #if os(iOS)
        ColorPicker(selection: Binding(get: { picking ?? current }, set: pick), supportsOpacity: false) {
            Text("Custom Color")
        }
        .labelsHidden()
        .help(String(localized: "Custom Color"))
        #else
        Button {
            MacColorPanel.shared.open(with: NSColor(current)) { onPick(Color(nsColor: $0)) }
        } label: {
            Circle()
                .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                .frame(width: size, height: size)
                .overlay(Circle().fill(.background).padding(size * 0.2))
                .overlay(Circle().fill(current).padding(size * 0.28))
        }
        .buttonStyle(.plain)
        .help(String(localized: "Custom Color"))
        .accessibilityLabel(String(localized: "Custom Color"))
        #endif
    }

    private func pick(_ color: Color) {
        picking = color
        commit?.cancel()
        commit = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            picking = nil
            onPick(color)
        }
    }
}

extension View {
    /// Opens the system color picker (from a menu, where a color well can't go)
    /// and reports the color chosen.
    func customColorPicker(isPresented: Binding<Bool>, initial: HighlightColor,
                           onPick: @escaping (HighlightColor) -> Void) -> some View {
        modifier(CustomColorPicker(isPresented: isPresented, initial: initial, onPick: onPick))
    }
}

private struct CustomColorPicker: ViewModifier {
    @Binding var isPresented: Bool
    let initial: HighlightColor
    let onPick: (HighlightColor) -> Void
    @AppStorage("customColors") private var recent = ""

    private func finish(_ color: HighlightColor) {
        recent = HighlightColor.remembering(color, in: recent)
        onPick(color)
    }

    #if os(iOS)
    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            SystemColorPicker(initial: initial.platformColor) { finish(HighlightColor(picked: Color(uiColor: $0))) }
                .presentationDetents([.medium, .large])
        }
    }
    #else
    func body(content: Content) -> some View {
        content.onChange(of: isPresented) { _, open in
            guard open else { return }
            isPresented = false
            MacColorPanel.shared.open(with: initial.platformColor) { finish(HighlightColor(picked: Color(nsColor: $0))) }
        }
    }
    #endif
}

#if os(iOS)
import UIKit

/// The iOS color picker; the color is reported when it is closed.
private struct SystemColorPicker: UIViewControllerRepresentable {
    let initial: UIColor
    let onDone: (UIColor) -> Void

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.selectedColor = initial
        picker.supportsAlpha = false
        picker.title = String(localized: "Custom Color")
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIColorPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(initial: initial, onDone: onDone) }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        let initial: UIColor
        let onDone: (UIColor) -> Void
        private var chosen: UIColor?

        init(initial: UIColor, onDone: @escaping (UIColor) -> Void) {
            self.initial = initial
            self.onDone = onDone
        }

        func colorPickerViewController(_ picker: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            chosen = color
        }

        func colorPickerViewControllerDidFinish(_ picker: UIColorPickerViewController) {
            if let chosen { onDone(chosen) }
        }
    }
}
#else
import AppKit

/// The Mac Colors panel; the color is reported once it stays put for a moment.
@MainActor
final class MacColorPanel: NSObject {
    static let shared = MacColorPanel()
    private var onPick: ((NSColor) -> Void)?
    private var commit: Task<Void, Never>?

    func open(with color: NSColor, onPick: @escaping (NSColor) -> Void) {
        self.onPick = onPick
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.setTarget(nil)
        panel.color = color
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.isContinuous = true
        panel.orderFront(nil)
    }

    @objc private func changed(_ panel: NSColorPanel) {
        let color = panel.color
        commit?.cancel()
        commit = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.onPick?(color)
        }
    }
}
#endif
