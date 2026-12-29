import AVKit
import QuickLook
import SwiftUI

// A file Claude sent, full screen in Apple's viewer (PDFs, documents, videos). The bar above it is our
// own: Apple's close button sits in a part of the screen run by another process and did not always react.
struct FileViewer: View {
    let url: URL
    let close: () -> Void
    @State private var text: String?
    @State private var ready = false   // looked at the file: words, or something for Apple's viewer

    // Code, notes and logs, which Apple's viewer often can't show (.ts is a video to it).
    private static func text(_ url: URL) -> String? {
        let apple = ["pdf", "html", "htm", "csv", "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "svg"]
        guard !isVideo(url.lastPathComponent), !apple.contains(url.pathExtension.lowercased()),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size < 2 << 20,
              let d = try? Data(contentsOf: url), !d.contains(0) else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func isVideo(_ name: String) -> Bool { ["mp4", "mov", "m4v"].contains((name as NSString).pathExtension.lowercased()) }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: close) { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Close file")
                Text(url.lastPathComponent).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity)
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Share or save")
            }
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            if Self.isVideo(url.lastPathComponent) { Movie(url: url).ignoresSafeArea(edges: .bottom) }
            else if !ready { Color.black }
            else if let text { Words(text: text).ignoresSafeArea(edges: .bottom) }
            else { Preview(url: url).ignoresSafeArea(edges: .bottom) }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { text = Self.text(url); ready = true }
    }
}

// Apple's video player, playing at once and with sound even when the phone is on silent.
private struct Movie: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController()
        let player = AVPlayer(url: url)
        c.player = player
        // Off the main thread: it waits for the sound system.
        DispatchQueue.global(qos: .userInitiated).async {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            DispatchQueue.main.async { [weak c] in if c?.player === player { player.play() } }
        }
        return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ c: AVPlayerViewController, coordinator: ()) {
        c.player?.pause()
        c.player = nil
        // Music from another app may go on.
        DispatchQueue.global().async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}

private struct Words: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.alwaysBounceVertical = true
        v.backgroundColor = .black
        v.textColor = .white
        v.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 40, right: 10)
        v.text = text
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {}
}

private struct Preview: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Source { Source(url) }
    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
