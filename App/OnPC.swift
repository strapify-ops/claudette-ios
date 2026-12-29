import SwiftUI
import UIKit

// "Do this on the PC" links: a link in a reply that ends in #on-pc. The page opens in Chrome on the PC, in front,
// then the Remote Desktop app opens on that PC, so the owner lands on exactly the page Claude needs him on.
@MainActor @Observable final class OnPC {
    static let shared = OnPC()
    static func wants(_ u: URL) -> Bool { ["http", "https"].contains(u.scheme?.lowercased() ?? "") && u.fragment?.hasSuffix("on-pc") == true }

    var page: String?      // being opened
    var error: String?; var title = ""
    private var turn = 0

    func open(_ url: URL) {
        turn += 1
        let mine = turn
        page = url.host() ?? "the page"
        error = nil
        Task {
            do {
                let link = try await API.shared.openOnPC(url)
                guard turn == mine else { return }   // closed, or another link tapped meanwhile
                page = nil
                if !(await UIApplication.shared.open(link)) { fail("The page is open on your PC, but the Remote Desktop app is not on this iPhone.", title: "Remote Desktop did not open") }
            } catch {
                guard turn == mine else { return }
                fail(error is URLError ? "Your PC did not answer, so the page may not be open there. Tap the link again." : error.localizedDescription)
            }
        }
    }
    func close() { turn += 1; page = nil; error = nil }
    private func fail(_ why: String, title t: String = "Not opened") { page = nil; title = t; error = why }
}

struct OnPCNote: View {
    private var it: OnPC { .shared }
    var body: some View {
        if it.page != nil || it.error != nil {
            HStack(spacing: 10) {
                if it.error == nil { ProgressView() } else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.error == nil ? "Opening on your PC…" : it.title).font(.subheadline.weight(.medium))
                    Text(it.error ?? it.page ?? "").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 8)
                Spacer(minLength: 0)
                Button { it.close() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            .padding(.leading, 12)
            .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 12))
            .shadow(radius: 6)
            .padding(.horizontal, 12).padding(.top, 6)
        }
    }
}

extension API {
    // Answers with the link that opens this PC in the Remote Desktop app.
    func openOnPC(_ url: URL) async throws -> URL {
        struct Reply: Decodable { var ok: Bool?; var error: String?; var open: String? }
        var req = try request("/api/pc/open", method: "POST")
        req.timeoutInterval = 100   // it waits its turn behind a message being typed on the PC
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": url.absoluteString])
        let (d, status) = try await send(req)
        if status == 401 { throw APIError.signedOut }
        if status == 404 { throw APIError.server("CodeBypass on your PC is too old for this link.") }
        let r = try? JSONDecoder().decode(Reply.self, from: d)
        guard r?.ok == true, let link = r?.open.flatMap(URL.init(string:)), link.scheme == "remotedesktop" else { throw APIError.server(r?.error ?? "Your PC said \(status)") }
        return link
    }
}
