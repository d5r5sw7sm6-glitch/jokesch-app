import PencilKit
import SwiftUI

extension UIColor {
    /// Tinte für Unterschrift und Skizze
    static let jkInk = UIColor(hex: 0x14284B)
}

/// Meldet, wenn sich ihre Größe ändert (Drehen, Tastatur)
final class ResizingCanvas: PKCanvasView {
    var resized: (() -> Void)?
    private var known = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != known else { return }
        known = bounds.size
        resized?()
    }
}

/// Zeichenfläche für Stift und Finger, immer dunkle Tinte auf weißem Grund.
/// Passt das Gezeichnete nach dem Drehen nicht mehr hinein, wird es verkleinert gezeigt.
struct InkCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var width: CGFloat = 4
    var erasing = false
    var label: String

    func makeUIView(context: Context) -> ResizingCanvas {
        let v = ResizingCanvas()
        v.drawingPolicy = .anyInput
        v.overrideUserInterfaceStyle = .light
        v.backgroundColor = .clear
        v.isOpaque = false
        v.isScrollEnabled = false
        v.drawing = drawing
        v.delegate = context.coordinator
        v.isAccessibilityElement = true
        v.accessibilityLabel = label
        v.accessibilityIdentifier = label
        v.resized = { [weak v, weak c = context.coordinator] in if let v { c?.fit(v) } }
        return v
    }

    func updateUIView(_ v: ResizingCanvas, context: Context) {
        context.coordinator.parent = self
        if v.drawing != drawing {
            context.coordinator.remember(drawing)
            v.drawing = drawing
        }
        v.tool = erasing ? PKEraserTool(.vector) : PKInkingTool(.pen, color: .jkInk, width: width)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: InkCanvas
        /// Zuletzt Gezeichnetes in voller Größe
        private var original: PKDrawing
        /// Verkleinerte Fassung davon, falls gerade eine zu sehen ist
        private var fitted: PKDrawing?
        private var redrawing = false
        private var usingTool = false
        private var redraw: Task<Void, Never>?

        init(_ parent: InkCanvas) {
            self.parent = parent
            original = parent.drawing
        }

        func remember(_ drawing: PKDrawing) {
            guard drawing != fitted else { return }
            original = drawing
            fitted = nil
        }

        func fit(_ v: PKCanvasView) {
            let box = v.bounds.insetBy(dx: 12, dy: 12), ink = original.bounds
            guard !original.strokes.isEmpty, box.width > 40, box.height > 40, ink.width > 0, ink.height > 0 else { return }
            var shown = original
            if !v.bounds.contains(ink) {
                let scale = min(1, box.width / ink.width, box.height / ink.height)
                shown = original.transformed(using: CGAffineTransform(translationX: -ink.midX, y: -ink.midY)
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY)))
                fitted = shown
            } else {
                fitted = nil
            }
            if v.drawing != shown { v.drawing = shown }
            // PencilKit zeigt nach dem Drehen sonst eine leere Fläche: nach der Animation einmal neu zeichnen
            redraw?.cancel()
            redraw = Task { [weak self, weak v] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, let v, !Task.isCancelled, !self.usingTool else { return }
                let current = v.drawing
                self.redrawing = true
                v.drawing = PKDrawing()
                v.drawing = current
                self.redrawing = false
            }
        }

        func canvasViewDidBeginUsingTool(_ v: PKCanvasView) { usingTool = true }
        func canvasViewDidEndUsingTool(_ v: PKCanvasView) { usingTool = false }

        func canvasViewDrawingDidChange(_ v: PKCanvasView) {
            guard !redrawing else { return }
            remember(v.drawing)
            guard parent.drawing != v.drawing else { return }
            let new = v.drawing
            // nicht mitten in einer Aktualisierung der Ansicht zurückschreiben
            DispatchQueue.main.async { self.parent.drawing = new }
        }
    }
}

enum Ink {
    /// Gezeichnetes als Bild, knapp beschnitten; nil = leer. Immer in der hellen Darstellung, sonst wird die Tinte weiß.
    static func image(_ data: Data?, scale: CGFloat = 3) -> UIImage? {
        guard let data, let drawing = try? PKDrawing(data: data), !drawing.bounds.isEmpty, !drawing.bounds.isNull else { return nil }
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: drawing.bounds.insetBy(dx: -8, dy: -8), scale: scale)
        }
        return image
    }
}

/// Skizze mit Stift oder Finger zeichnen, wird eine eigene Seite im PDF
struct SketchSheet: View {
    let onSave: (Data) -> Void
    @State private var drawing: PKDrawing
    @State private var erasing = false
    @Environment(\.dismiss) private var dismiss

    init(drawing: Data? = nil, onSave: @escaping (Data) -> Void) {
        self.onSave = onSave
        _drawing = State(initialValue: drawing.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing())
    }

    var body: some View {
        NavigationStack {
            InkCanvas(drawing: $drawing, width: 3, erasing: erasing, label: "Zeichenfläche")
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.jkLine))
                .padding(NoteLayout.isPhone ? 12 : 20)
                .background(Color.jkBackground.ignoresSafeArea())
                .navigationTitle("Skizze")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                    // Auf dem iPhone ist oben kein Platz für alle vier Knöpfe
                    ToolbarItemGroup(placement: NoteLayout.isPhone ? .bottomBar : .primaryAction) {
                        Button { erasing.toggle() } label: { Label(erasing ? "Stift" : "Radierer", systemImage: erasing ? "pencil.tip" : "eraser") }
                        Button("Leeren", systemImage: "trash") { drawing = PKDrawing() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Übernehmen") {
                            onSave(drawing.dataRepresentation())
                            dismiss()
                        }
                        .disabled(drawing.strokes.isEmpty)
                    }
                }
        }
        .interactiveDismissDisabled(!drawing.strokes.isEmpty)
    }
}
