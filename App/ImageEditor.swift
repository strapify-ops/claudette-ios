import SwiftUI
import PencilKit

// Mark up a picture before sending it: draw with a finger or Apple Pencil in a few colours, undo,
// and add text labels that can be dragged into place. Done returns the edited copy.
struct EditLabel: Identifiable {
    let id = UUID()
    var text: String
    var color: UIColor
    var x: CGFloat   // centre, as a share of the picture's width and height (0 to 1)
    var y: CGFloat
}

final class CanvasHolder: ObservableObject {
    weak var view: PKCanvasView?
}

struct ImageEditor: View {
    let image: UIImage
    let cancel: () -> Void
    let done: (UIImage) -> Void

    static let colors: [UIColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]
    @State private var drawing = PKDrawing()
    @State private var color: UIColor = .systemRed
    @State private var labels: [EditLabel] = []
    @State private var askText = false
    @State private var newText = ""
    @State private var dragStart: [UUID: CGPoint] = [:]
    @StateObject private var holder = CanvasHolder()

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let fit = Self.fit(image.size, in: geo.size)
                ZStack {
                    Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height)
                    DrawCanvas(drawing: $drawing, color: color, holder: holder).frame(width: fit.width, height: fit.height)
                    ForEach(labels) { l in
                        Text(l.text)
                            .font(.system(size: max(14, fit.width * 0.05), weight: .bold))
                            .foregroundStyle(Color(l.color))
                            .shadow(color: l.color == .black ? .white : .black, radius: 2)
                            .position(x: l.x * fit.width, y: l.y * fit.height)
                            .gesture(DragGesture().onChanged { g in
                                guard let i = labels.firstIndex(where: { $0.id == l.id }) else { return }
                                let start = dragStart[l.id] ?? CGPoint(x: labels[i].x, y: labels[i].y)
                                dragStart[l.id] = start
                                labels[i].x = min(1, max(0, start.x + g.translation.width / fit.width))
                                labels[i].y = min(1, max(0, start.y + g.translation.height / fit.height))
                            }.onEnded { _ in dragStart[l.id] = nil })
                    }
                    .frame(width: fit.width, height: fit.height)
                }
                .frame(width: fit.width, height: fit.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .background(Color.black)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 14) {
                    ForEach(Array(Self.colors.enumerated()), id: \.offset) { _, c in
                        Button { color = c } label: {
                            Circle().fill(Color(c)).frame(width: 28, height: 28)
                                .overlay(Circle().stroke(Color.white, lineWidth: color == c ? 3 : 1))
                        }
                    }
                    Spacer()
                    Button { newText = ""; askText = true } label: { Image(systemName: "textformat").font(.title3) }
                    Button { undo() } label: { Image(systemName: "arrow.uturn.backward").font(.title3) }
                        .disabled(drawing.strokes.isEmpty && labels.isEmpty)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.bar)
            }
            .navigationTitle("Edit picture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { done(render()) } }
            }
            .alert("Add a text label", isPresented: $askText) {
                TextField("Text", text: $newText)
                Button("Add") {
                    let t = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { labels.append(EditLabel(text: t, color: color, x: 0.5, y: 0.5)) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("It appears in the middle in the chosen colour. Drag it into place.") }
        }
        .preferredColorScheme(.dark)
    }

    // The newest thing goes first: the last label if one was added after the last stroke is unknown,
    // so labels are undone first, then strokes.
    private func undo() {
        if !labels.isEmpty { labels.removeLast(); return }
        if let um = holder.view?.undoManager, um.canUndo { um.undo() }
        else if !drawing.strokes.isEmpty { drawing = PKDrawing(strokes: Array(drawing.strokes.dropLast())) }
    }

    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let k = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    // The picture at its own size with the drawing and the labels burnt in.
    private func render() -> UIImage {
        let size = image.size
        let canvas = holder.view?.bounds.size ?? size
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let strokes = drawing
        let labelList = labels
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            if !strokes.strokes.isEmpty, canvas.width > 0 {
                // Rendered as "light" so the colours stay exactly as picked.
                var ink = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    ink = strokes.image(from: CGRect(origin: .zero, size: canvas), scale: max(1, size.width / canvas.width))
                }
                ink.draw(in: CGRect(origin: .zero, size: size))
            }
            for l in labelList {
                let font = UIFont.systemFont(ofSize: max(14, size.width * 0.05), weight: .bold)
                let shadow = NSShadow()
                shadow.shadowColor = l.color == .black ? UIColor.white : UIColor.black
                shadow.shadowBlurRadius = max(2, size.width * 0.004)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: l.color, .shadow: shadow]
                let s = l.text as NSString
                let box = s.size(withAttributes: attrs)
                s.draw(at: CGPoint(x: l.x * size.width - box.width / 2, y: l.y * size.height - box.height / 2), withAttributes: attrs)
            }
        }
    }
}

struct DrawCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var color: UIColor
    let holder: CanvasHolder

    func makeUIView(context: Context) -> PKCanvasView {
        let v = PKCanvasView()
        v.drawingPolicy = .anyInput          // a finger draws too, not only Apple Pencil
        v.backgroundColor = .clear
        v.isOpaque = false
        v.overrideUserInterfaceStyle = .light // keeps ink colours as picked in dark mode
        v.isScrollEnabled = false
        v.tool = PKInkingTool(.pen, color: color, width: 6)
        v.delegate = context.coordinator
        holder.view = v
        return v
    }

    func updateUIView(_ v: PKCanvasView, context: Context) {
        v.tool = PKInkingTool(.pen, color: color, width: 6)
        if v.drawing != drawing { v.drawing = drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: DrawCanvas
        init(_ p: DrawCanvas) { parent = p }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if parent.drawing != canvasView.drawing { parent.drawing = canvasView.drawing }
        }
    }
}
