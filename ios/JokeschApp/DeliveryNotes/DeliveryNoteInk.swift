import PencilKit
import SwiftUI

extension UIColor {
    /// Tinte für Unterschrift und Skizze
    static let jkInk = UIColor(hex: 0x14284B)
}

/// Zeichenfläche für Stift und Finger, immer dunkle Tinte auf weißem Grund
struct InkCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var width: CGFloat = 4
    var erasing = false
    var label: String

    func makeUIView(context: Context) -> PKCanvasView {
        let v = PKCanvasView()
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
        return v
    }

    func updateUIView(_ v: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if v.drawing != drawing { v.drawing = drawing }
        v.tool = erasing ? PKEraserTool(.vector) : PKInkingTool(.pen, color: .jkInk, width: width)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: InkCanvas
        init(_ parent: InkCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ v: PKCanvasView) {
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
