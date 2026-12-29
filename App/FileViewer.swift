import AVKit
import QuickLook
import SwiftUI

// A file Claude sent, full screen in Apple's viewer (PDFs, documents, videos). The bar above it is our
// own: Apple's close button sits in a part of the screen run by another process and did not always react.
struct FileViewer: View {
    let url: URL
    let close: () -> Void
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
            else { Preview(url: url).ignoresSafeArea(edges: .bottom) }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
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
