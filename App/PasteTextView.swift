import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The reply box. A UITextView rather than a SwiftUI TextField so Paste also takes images,
// screenshots and files from the clipboard and turns them into attachments.
struct PasteTextView: View {
    @Binding var text: String
    var placeholder: String
    var maxLines: CGFloat = 8
    let onFiles: ([Attachment]) -> Void

    var body: some View {
        PasteBox(text: $text, placeholder: placeholder, maxLines: maxLines, onFiles: onFiles)
            .padding(.horizontal, -PasteBoxView.room.width).padding(.vertical, -PasteBoxView.room.height)
    }
}

private struct PasteBox: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var maxLines: CGFloat
    let onFiles: ([Attachment]) -> Void

    func makeUIView(context: Context) -> PasteBoxView {
        let outer = PasteBoxView(), v = outer.box
        v.delegate = context.coordinator
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.backgroundColor = .clear
        v.textColor = .label
        v.isScrollEnabled = false
        v.textContainerInset = UIEdgeInsets(top: 8, left: 2, bottom: 8, right: 2)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.onFiles = onFiles
        v.placeholderLabel.text = placeholder
        return outer
    }

    func updateUIView(_ outer: PasteBoxView, context: Context) {
        let v = outer.box
        if v.text != text { v.text = text }
        v.onFiles = onFiles
        v.placeholderLabel.text = placeholder
        v.placeholderLabel.isHidden = !text.isEmpty
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView outer: PasteBoxView, context: Context) -> CGSize? {
        let v = outer.box, room = PasteBoxView.room
        let w = proposal.width ?? 280
        let fit = v.sizeThatFits(CGSize(width: w - 2 * room.width, height: .greatestFiniteMagnitude))
        let maxH = (v.font?.lineHeight ?? 20) * maxLines + 16
        v.isScrollEnabled = fit.height > maxH
        return CGSize(width: w, height: min(fit.height, maxH) + 2 * room.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PasteBox
        init(_ p: PasteBox) { parent = p }
        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
            (tv as? PastingTextView)?.placeholderLabel.isHidden = !tv.text.isEmpty
            tv.superview?.invalidateIntrinsicContentSize()
        }
    }
}

// The box with some room around it that takes touches while words are selected: the knob of a selection handle on the
// first or last line sticks out of the box, and a finger on that part reached nobody.
final class PasteBoxView: UIView {
    static let room = CGSize(width: 8, height: 12)
    let box = PastingTextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(box)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        box.frame = bounds.insetBy(dx: Self.room.width, dy: Self.room.height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit !== self { return hit }
        return box.isFirstResponder && box.selectedRange.length > 0 ? box : nil
    }
}

final class PastingTextView: UITextView {
    private let swipe = SwipeDownToClose()
    var onFiles: (([Attachment]) -> Void)?
    let placeholderLabel = UILabel()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.numberOfLines = 1
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
        addGestureRecognizer(swipe)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            placeholderLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -14),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    // A swipe down on the reply bar. One that started in this box is up to `swipe`.
    @objc func swipedDownOnBar() {
        if !swipe.hasFinger { resignFirstResponder() }
    }

    private var clipboardHasFiles: Bool {
        let pb = UIPasteboard.general
        return pb.hasImages || pb.itemProviders.contains { p in p.registeredTypeIdentifiers.contains { UTType($0)?.conforms(to: .fileURL) == true || UTType($0)?.conforms(to: .pdf) == true } }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return UIPasteboard.general.hasStrings || clipboardHasFiles }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general
        var files: [Attachment] = []
        if pb.hasImages, let imgs = pb.images {
            files = imgs.compactMap { Attachment.photo($0, name: "pasted") }
        } else {
            for p in pb.itemProviders {
                for t in p.registeredTypeIdentifiers {
                    guard let ut = UTType(t), !ut.conforms(to: .text), !(ut.conforms(to: .url) && !ut.conforms(to: .fileURL)) else { continue }
                    let sema = DispatchSemaphore(value: 0)
                    var got: Attachment?
                    p.loadDataRepresentation(forTypeIdentifier: t) { d, _ in
                        if let d { got = Attachment(name: (p.suggestedName ?? "pasted") + (ut.preferredFilenameExtension.map { "." + $0 } ?? ""), data: d, preview: UIImage(data: d)) }
                        sema.signal()
                    }
                    _ = sema.wait(timeout: .now() + 5)
                    if let got { files.append(got) }
                    break
                }
            }
        }
        if !files.isEmpty {
            onFiles?(files)
            if pb.hasStrings && !pb.hasImages { super.paste(sender) }
        } else {
            super.paste(sender)
        }
    }
}

// Swiping down from inside the box closes the keyboard. Follows the finger without ever taking it from iOS, and leaves
// the keyboard alone when the finger is for the text: on a selection handle, the cursor or the magnifier, or scrolling
// back up in a long text. (Dragging a handle down used to close the keyboard.)
final class SwipeDownToClose: UIGestureRecognizer {
    private var start = CGPoint.zero
    private var isForText = false
    private var isDown = false
    private var liftedAt = Date.distantPast
    // A finger is on the box, or was a moment ago: SwiftUI tells the reply bar of a finger slightly late.
    var hasFinger: Bool { isDown || -liftedAt.timeIntervalSinceNow < 0.3 }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    // One of the text's own gestures has the finger. Scrolling doesn't count: a short text only bounces.
    private var isTakenByText: Bool {
        (view?.gestureRecognizers ?? []).contains {
            $0 !== self && $0 !== (view as? UIScrollView)?.panGestureRecognizer && [.began, .changed].contains($0.state)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard !isDown, let box = view as? UITextView, let touch = touches.first else { isForText = true; return }
        isDown = true
        start = touch.location(in: nil)
        isForText = box.isScrollEnabled && box.contentOffset.y > 0
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard !isForText, let now = touches.first?.location(in: nil), now.y - start.y > 12, now.y - start.y > abs(now.x - start.x) else { return }
        // The text may be taking the finger with this very movement: decide once everyone has seen it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let box = self.view, box.isFirstResponder, !self.isForText else { return }
            if self.isTakenByText { self.isForText = true } else { box.resignFirstResponder() }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .failed
    }

    override func reset() {
        super.reset()
        isDown = false
        liftedAt = Date()
    }
}
