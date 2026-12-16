import PencilKit
import SwiftUI

/// Where to write the answer while recalling it: by hand (iPad) or typed.
/// It grows with what is written and is cleared at every question.
struct ReviewAnswerPad: View {
    @Binding var text: String
    @Binding var drawing: PKDrawing
    /// Times the answer was started over on this question.
    @Binding var rewrites: Int
    var typing: FocusState<Bool>.Binding
    @AppStorage("reviewPadExpanded") private var expanded = true
    #if os(iOS)
    @AppStorage("reviewPadMode") private var mode = Mode.handwriting
    #else
    @State private var mode = Mode.typing
    #endif

    enum Mode: String {
        case handwriting, typing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("Your Answer").font(.title3.weight(.semibold))
                        if rewrites > 0 {
                            Text("Try \(rewrites + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse" : "Expand")
                Spacer()
                if expanded {
                    #if os(iOS)
                    Picker("Mode", selection: $mode) {
                        Label("Write", systemImage: "pencil.tip").tag(Mode.handwriting)
                        Label("Type", systemImage: "keyboard").tag(Mode.typing)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .fixedSize()
                    #endif
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            text = ""
                            drawing = PKDrawing()
                            rewrites += 1
                        }
                    } label: {
                        Label("Start Over", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(text.isEmpty && drawing.strokes.isEmpty)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Clear what you wrote and write the answer again – ⌘R")
                }
            }
            if expanded {
                Group {
                    switch mode {
                    case .typing:
                        TextEditor(text: $text)
                            .focused(typing)
                            .font(.system(.body, design: .serif))
                            .lineSpacing(3)
                            .scrollDisabled(true)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 180, alignment: .topLeading)
                            .overlay(alignment: .topLeading) {
                                if text.isEmpty {
                                    Text("Write everything you remember: definitions, steps, formulas…")
                                        .font(.system(.body, design: .serif))
                                        .foregroundStyle(.tertiary)
                                        .padding(.top, 8)
                                        .padding(.leading, 5)
                                        .allowsHitTesting(false)
                                }
                            }
                            .padding(10)
                    case .handwriting:
                        #if os(iOS)
                        HandwritingPad(drawing: $drawing)
                        #else
                        EmptyView()
                        #endif
                    }
                }
                .background(Color.pageBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.quaternary)
                }
                .transition(.opacity)
            }
        }
    }
}

#if os(iOS)
/// Ruled paper for Apple Pencil that grows as you get near the bottom.
/// Fingers scroll the page; the Pencil writes.
private struct HandwritingPad: View {
    @Binding var drawing: PKDrawing
    @State private var tool = PadTool.pen(.black)
    @State private var extra: CGFloat = 0

    private static let lineSpacing: CGFloat = 34
    private static let minimumHeight: CGFloat = 340

    enum PadTool: Hashable {
        case pen(PenColor), marker, eraser
    }

    enum PenColor: Hashable, CaseIterable {
        case black, blue, red
        var color: UIColor {
            switch self {
            case .black: UIColor(red: 0.1, green: 0.1, blue: 0.14, alpha: 1)
            case .blue: UIColor(red: 0.1, green: 0.32, blue: 0.85, alpha: 1)
            case .red: UIColor(red: 0.85, green: 0.15, blue: 0.15, alpha: 1)
            }
        }
    }

    private var height: CGFloat {
        let written = drawing.strokes.isEmpty ? 0 : drawing.bounds.maxY
        // Always room for a few more lines under the last one.
        return max(Self.minimumHeight, written + Self.lineSpacing * 5) + extra
    }

    var body: some View {
        VStack(spacing: 0) {
            toolBar
            Divider()
            ZStack(alignment: .top) {
                Canvas { context, size in
                    var y = Self.lineSpacing
                    while y < size.height {
                        context.stroke(Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: size.width, y: y))
                        }, with: .color(Color(red: 0.55, green: 0.66, blue: 0.8).opacity(0.45)), lineWidth: 0.7)
                        y += Self.lineSpacing
                    }
                }
                PadCanvas(drawing: $drawing, tool: tool)
            }
            .frame(height: height)
            .background(.white)
            .animation(.snappy(duration: 0.25), value: height)
            Button {
                extra += Self.lineSpacing * 8
            } label: {
                Label("More Space", systemImage: "arrow.down.to.line")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderless)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: drawing.strokes.isEmpty) { _, empty in if empty { extra = 0 } }
    }

    private var toolBar: some View {
        HStack(spacing: 14) {
            ForEach(PenColor.allCases, id: \.self) { pen in
                Button {
                    tool = .pen(pen)
                } label: {
                    Circle().fill(Color(uiColor: pen.color))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(.primary.opacity(tool == .pen(pen) ? 0.7 : 0), lineWidth: 2).padding(-4))
                }
                .buttonStyle(.plain)
            }
            Divider().frame(height: 20)
            toolButton(.marker, symbol: "highlighter", label: "Highlighter")
            toolButton(.eraser, symbol: "eraser", label: "Eraser")
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func toolButton(_ value: PadTool, symbol: String, label: LocalizedStringKey) -> some View {
        Button {
            tool = value
        } label: {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(tool == value ? Color.accentColor : .secondary)
                .frame(width: 30, height: 28)
                .background(tool == value ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
}

private struct PadCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let tool: HandwritingPad.PadTool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        #if targetEnvironment(simulator)
        canvas.drawingPolicy = .anyInput
        #else
        // Fingers scroll the review; the Pencil writes.
        canvas.drawingPolicy = .pencilOnly
        #endif
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        // Holding the pen still at the end of a stroke makes it a straight line.
        context.coordinator.straightLine = StraightLineAssist(canvas: canvas, host: canvas)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if canvas.drawing != drawing { canvas.drawing = drawing }
        switch tool {
        case .pen(let pen): canvas.tool = PKInkingTool(.pen, color: pen.color, width: 2.4)
        case .marker: canvas.tool = PKInkingTool(.marker, color: UIColor(red: 1, green: 0.85, blue: 0, alpha: 1), width: 18)
        case .eraser: canvas.tool = PKEraserTool(.vector)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PadCanvas
        var straightLine: StraightLineAssist?
        init(_ parent: PadCanvas) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if parent.drawing != canvasView.drawing { parent.drawing = canvasView.drawing }
        }
    }
}
#endif
