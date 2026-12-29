import SwiftUI
import UIKit

// Files Claude sent (videos, PDFs and so on), fetched from the PC in pieces. A dropped signal or a trip
// out of the app costs one piece, not the whole file: what arrived is on disk, and it carries on there.
@MainActor
final class FileFetch: ObservableObject {
    static let shared = FileFetch()

    // How much of each file has arrived, 0 to 1, for those on their way. Kept here and not in the card,
    // so a card that is drawn again while Claude writes still shows it.
    @Published private(set) var progress: [String: Double] = [:]
    private var running: [String: Task<URL, Error>] = [:]

    nonisolated private static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("files", isDirectory: true)

    private init() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let saved = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let saved, saved < Date().addingTimeInterval(-3 * 86400) { try? fm.removeItem(at: f) }
        }
    }

    nonisolated static func clear() { try? FileManager.default.removeItem(at: dir) }

    // The file on this phone, fetched first if it is not here yet. A second tap joins the first.
    func get(_ file: Message.SentFile, session: String) async throws -> URL {
        let id = "\(session)/\(file.k)"
        if let t = running[id] { return try await t.value }
        let t = Task { try await self.fetch(file, session: session, id: id) }
        running[id] = t
        progress[id] = 0
        // A little time to finish when the app is put away.
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(bg)
            bg = .invalid
        }
        defer {
            running[id] = nil
            progress[id] = nil
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
        }
        return try await t.value
    }

    private func fetch(_ file: Message.SentFile, session: String, id: String) async throws -> URL {
        let fm = FileManager.default
        let name = (file.name as NSString).lastPathComponent
        // The demo, and a PC that does not say the size: all in one go.
        guard let size = file.size, size > 0, let v = file.v, !v.isEmpty, v.allSatisfy(\.isHexDigit) else {
            let d = try await API.shared.imageData(session: session, key: file.k)
            let to = fm.temporaryDirectory.appendingPathComponent("sent-\(file.k)", isDirectory: true)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            let u = to.appendingPathComponent(name)
            try d.write(to: u, options: .atomic)
            return u
        }
        let home = Self.dir.appendingPathComponent(v, isDirectory: true)
        let whole = home.appendingPathComponent(name), part = home.appendingPathComponent(".part")
        if fm.fileExists(atPath: whole.path) { return whole }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        let out = try FileHandle(forWritingTo: part)
        defer { try? out.close() }
        var have = Int(try out.seekToEnd())
        if have > size { try out.truncate(atOffset: 0); have = 0 }

        // Pieces start small and grow while the signal holds. After a drop: small again, and a pause.
        let small = 256 << 10, big = 1 << 20
        var piece = small, drops = 0
        while have < size {
            progress[id] = Double(have) / Double(size)
            do {
                let d = try await API.shared.filePiece(session: session, key: file.k, v: v, from: have, len: min(piece, size - have))
                guard !d.isEmpty, d.count <= size - have else { throw APIError.server("Your PC sent the wrong part of the file. Tap again.") }
                try out.write(contentsOf: d)
                have += d.count
                piece = min(piece * 2, big)
                drops = 0
            } catch is URLError {
                try Task.checkCancellation()
                drops += 1
                piece = small
                guard drops < 12 else { throw APIError.server("The signal dropped at \(have * 100 / size)%. Tap to carry on.") }
                try await Task.sleep(for: .seconds(min(drops, 4)))
            }
        }
        try out.synchronize()
        try fm.moveItem(at: part, to: whole)
        return whole
    }
}
