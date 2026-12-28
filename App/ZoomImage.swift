import SwiftUI
import UIKit

// Full-screen image viewer: fits the image to the screen (folded or unfolded), centred,
// pinch to zoom up to 8x, double tap to zoom in/out, pan when zoomed, swipe down to close.
// With `edit` set (attachments not yet sent) it also offers the drawing and text editor.
struct ZoomImage: View {
    let image: UIImage?
    var edit: ((UIImage) -> Void)? = nil
    let close: () -> Void
    @State private var editing = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let image { ZoomScroll(image: image, onSwipeDown: close).ignoresSafeArea() }
            HStack {
                if edit != nil, image != nil {
                    Button { editing = true } label: {
                        Label("Edit", systemImage: "pencil.tip.crop.circle").font(.headline)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.gray.opacity(0.45), in: Capsule()).foregroundStyle(.white)
                    }
                }
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 30)).foregroundStyle(.white, .gray.opacity(0.5))
                }
            }.padding()
        }
        .fullScreenCover(isPresented: $editing) {
            if let image {
                ImageEditor(image: image, cancel: { editing = false }) { edited in
                    editing = false
                    edit?(edited)
                    close()
                }
            }
        }
    }
}

struct ZoomScroll: UIViewRepresentable {
    let image: UIImage
    var onSwipeDown: (() -> Void)? = nil

    func makeUIView(context: Context) -> CenteringScrollView {
        let v = CenteringScrollView()
        v.imageView.image = image
        v.onSwipeDown = onSwipeDown
        return v
    }
    func updateUIView(_ v: CenteringScrollView, context: Context) {
        v.onSwipeDown = onSwipeDown
        if v.imageView.image !== image { v.imageView.image = image; v.setNeedsLayout() }
    }
}

final class CenteringScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    var onSwipeDown: (() -> Void)?
    private var lastSize: CGSize = .zero
    private let alongside = AlongsideOthers()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        addSubview(imageView)
        let dbl = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        dbl.numberOfTapsRequired = 2
        addGestureRecognizer(dbl)
        // Swipe down to close, only while the picture is not zoomed in.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.delegate = alongside
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Re-fit whenever the view size changes (fold/unfold, rotation).
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let img = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != lastSize {
            lastSize = bounds.size
            zoomScale = 1
            imageView.transform = .identity
            let fit = min(bounds.width / img.size.width, bounds.height / img.size.height)
            imageView.frame = CGRect(x: 0, y: 0, width: img.size.width * fit, height: img.size.height * fit)
            contentSize = imageView.frame.size
            minimumZoomScale = 1
            maximumZoomScale = max(8, 1 / fit)
        }
        centre()
    }

    private func centre() {
        let w = imageView.frame.width, h = imageView.frame.height
        contentInset = UIEdgeInsets(top: max(0, (bounds.height - h) / 2), left: max(0, (bounds.width - w) / 2), bottom: 0, right: 0)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
        let p = g.location(in: imageView)
        let s: CGFloat = 3
        let size = CGSize(width: bounds.width / s, height: bounds.height / s)
        zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard zoomScale <= 1.01, onSwipeDown != nil else { return }
        let t = g.translation(in: self)
        switch g.state {
        case .changed:
            guard t.y > 0, abs(t.y) > abs(t.x) else { return }
            imageView.transform = CGAffineTransform(translationX: 0, y: t.y)
            backgroundColor = UIColor.black.withAlphaComponent(max(0.3, 1 - t.y / 500))
        case .ended, .cancelled:
            if g.state == .ended, t.y > 110 || g.velocity(in: self).y > 900, abs(t.y) > abs(t.x) {
                onSwipeDown?()
            } else {
                UIView.animate(withDuration: 0.2) { self.imageView.transform = .identity; self.backgroundColor = .black }
            }
        default: break
        }
    }
}

// Lets the swipe-down recogniser run next to the scroll view's own gestures.
final class AlongsideOthers: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
