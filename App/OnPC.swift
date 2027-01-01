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
    var signingIn: Bool { page == Self.login }
    private static let login = "Claude's sign-in page"

    func open(_ url: URL) { go(url.host() ?? "the page", again: "Tap the link again.") { (try await API.shared.openOnPC(url), nil) } }

    // Claude is signed out on the PC: its sign-in page comes up there, and the owner signs in through Remote Desktop.
    func signIn() { go(Self.login, again: "Tap Sign in again.") { try await API.shared.openSignIn() } }
    // The other sign-in there, which only suggested replies need.
    func signInForSuggestions() { go("The sign-in for suggested replies", again: "Try again from the menu.") { try await API.shared.openSignIn("?for=suggest") } }

    private func go(_ what: String, again: String, _ ask: @escaping () async throws -> (link: URL?, note: String?)) {
        turn += 1
        let mine = turn
        page = what
        error = nil
        Task {
            do {
                let (link, note) = try await ask()
                guard turn == mine else { return }   // closed, or another link tapped meanwhile
                page = nil
                if let link {
                    if !(await UIApplication.shared.open(link)) { fail("\(note ?? "The page is open on your PC"), but the Remote Desktop app is not on this iPhone.", title: "Remote Desktop did not open") }
                } else { fail(note ?? "Your PC has nothing to sign in to right now.", title: "Nothing to open") }
            } catch {
                guard turn == mine else { return }
                fail(error is URLError ? "Your PC did not answer, so the page may not be open there. \(again)" : error.localizedDescription)
            }
            await Store.shared.checkHealth(now: true)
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

// Claude on the PC needs the owner to sign in again: what that means right now, and the button that leads there.
struct SignInCard: View {
    let l: PCLogin
    var slim = false    // one line, above the message box
    var title: String {
        if l.why == "payment" { return "Claude on your PC has a payment problem" }
        if l.why == "approve" { return "Claude on your PC waits for your OK" }
        return l.out ? "Claude on your PC is signed out" : "Claude on your PC wants a new sign-in"
    }
    var more: String {
        let n = l.waiting ?? 0
        let held = n == 0 ? "" : n == 1 ? " 1 message is waiting and goes out by itself after that." : " \(n) messages are waiting and go out by themselves after that."
        if !l.out { return "Everything still works for now. Signing in stops nothing that runs." }
        if l.why == "payment" { return "Nothing runs until that is settled." + held }
        return (l.page == true ? "The sign-in page is open there." : "Nothing runs until you sign in again.") + held
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: l.out ? "exclamationmark.triangle.fill" : "person.badge.key.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                if !slim { Text(more).font(.caption).foregroundStyle(.secondary) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(l.why == "payment" || l.why == "approve" ? "Open PC" : "Sign in") { OnPC.shared.signIn() }
                .font((slim ? Font.footnote : .subheadline).weight(.semibold)).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(slim ? .small : .regular)
                .disabled(OnPC.shared.signingIn)
                .accessibilityIdentifier("pc-sign-in")
        }
    }
}

extension API {
    // Brings Claude's sign-in page up on the PC. No link when Claude there asks for no sign-in after all.
    func openSignIn(_ which: String = "") async throws -> (link: URL?, note: String?) {
        struct Reply: Decodable { var ok: Bool?; var error: String?; var open: String?; var note: String?; var none: Bool? }
        var req = try request("/api/login/open" + which, method: "POST")
        req.timeoutInterval = 150   // behind a message being typed on the PC, and the page takes a while
        let (d, status) = try await send(req)
        if status == 401 { throw APIError.signedOut }
        let r = try? JSONDecoder().decode(Reply.self, from: d)
        guard r?.ok == true else { throw APIError.server(r?.error ?? "Your PC said \(status)") }
        if r?.none == true { return (nil, r?.note) }
        guard let link = r?.open.flatMap(URL.init(string:)), link.scheme == "remotedesktop" else { throw APIError.server((r?.note ?? "The page is open on your PC.") + " Remote Desktop is not set up there, so sign in at the PC.") }
        return (link, r?.note?.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }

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
