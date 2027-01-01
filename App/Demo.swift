import Foundation
import UIKit

// Demo mode: every screen with sample sessions, fully offline, for people (and App Review) with
// no PC paired. API.send hands requests here instead of the network; nothing leaves the phone.
final class Demo {
    static let shared = Demo()
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "demoMode") }
        set { UserDefaults.standard.set(newValue, forKey: "demoMode"); if newValue { shared.reset() } }
    }

    private let lock = NSLock()
    private var sessions: [[String: Any]] = []
    private var messages: [String: [[String: Any]]] = [:]
    private var counter = 0

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private func ts(_ minutesAgo: Double) -> String { Self.iso.string(from: Date().addingTimeInterval(-minutesAgo * 60)) }
    private func ms(_ minutesAgo: Double) -> Double { (Date().timeIntervalSince1970 - minutesAgo * 60) * 1000 }

    init() { reset() }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        counter = 0
        sessions = [
            ["id": "local_demo-1", "title": "Fix checkout rounding bug", "project": "shop-web", "archived": false, "created": ms(95), "activity": ms(6), "lastMessageAt": ms(6),
             "model": "claude-opus-5-5", "effort": "medium", "summary": "Rounding fixed in cart totals, 14 tests pass", "needsAction": "", "working": false],
            ["id": "local_demo-2", "title": "Add dark mode to the settings page", "project": "shop-web", "archived": false, "created": ms(20), "activity": ms(0.2), "lastMessageAt": ms(3),
             "model": "claude-sonnet-5-5", "effort": "low", "summary": "", "needsAction": "", "working": true],
            ["id": "local_demo-3", "title": "Weekly sales report script", "project": "reports", "archived": false, "created": ms(300), "activity": ms(42), "lastMessageAt": ms(42),
             "model": "claude-opus-5-5", "effort": "high", "summary": "Report script written", "needsAction": "Email the report each Monday, or just save it to the shared folder?", "working": false],
            ["id": "local_demo-4", "title": "Upgrade dependencies", "project": "shop-api", "archived": true, "created": ms(3000), "activity": ms(2900), "lastMessageAt": ms(2900),
             "model": "claude-haiku-5-5", "effort": "low", "summary": "12 packages upgraded, no breaking changes", "needsAction": "", "working": false],
        ]
        if UserDefaults.standard.string(forKey: "demoLogin") == "out" {
            sessions[0]["stopped"] = "Claude was signed out on your PC"
            sessions[0]["needsAction"] = "Stopped halfway: Claude was signed out on your PC"
        }
        let sent: [[String: Any]] = [["k": "f1", "name": "weekly-sales.png", "image": true]]
        messages = [
            "local_demo-1": [
                ["r": "user", "t": "Cart totals are a cent off on some orders with a 10% discount. Can you find out why and fix it?", "ts": ts(95)],
                ["r": "tool", "name": "Grep", "short": "Grep", "detail": "applyDiscount", "ts": ts(94)],
                ["r": "tool", "name": "Read", "short": "Read", "detail": "src/cart/totals.ts", "ts": ts(94)],
                ["r": "tool", "name": "Edit", "short": "Edit", "detail": "src/cart/totals.ts", "ts": ts(92)],
                ["r": "tool", "name": "Bash", "short": "Bash", "detail": "npm test -- cart", "ts": ts(91)],
                ["r": "shot", "imgs": ["i1"], "ts": ts(91)],
                ["r": "asst", "t": "Found it. The discount was applied to each line and rounded per line, so the cents drifted on carts with several items.\n\n**The fix:** discount the subtotal once, then round once.\n\n```ts\nconst discounted = Math.round(subtotalCents * (1 - rate));\n```\n\n| Cart | Before | After |\n|---|---|---|\n| 3 items, 10% off | $53.98 | $53.99 |\n| 7 items, 10% off | $121.46 | $121.47 |\n\nAll 14 cart tests pass. Nothing is committed yet.", "ts": ts(90)],
                ["r": "user", "t": "Nice. Commit it with a short message.", "ts": ts(8)],
                ["r": "tool", "name": "Bash", "short": "Bash", "detail": "git commit -m \"Round cart discount once\"", "ts": ts(7)],
                ["r": "asst", "t": "Committed as `a41c9e2`: *Round cart discount once, on the subtotal*. It is on your branch and not pushed.", "ts": ts(6)],
            ],
            "local_demo-2": [
                ["r": "user", "t": "Add a dark mode switch to the settings page and remember the choice.", "ts": ts(3)],
                ["r": "tool", "name": "Read", "short": "Read", "detail": "src/settings/Settings.tsx", "ts": ts(2)],
                ["r": "tool", "name": "Edit", "short": "Edit", "detail": "src/theme/theme.css", "ts": ts(1)],
                ["r": "tool", "name": "Bash", "short": "Bash", "detail": "npm run build", "ts": ts(0.3)],
            ],
            "local_demo-3": [
                ["r": "user", "t": "Write a script that builds a weekly sales report from the orders export.", "ts": ts(60)],
                ["r": "tool", "name": "Write", "short": "Write", "detail": "reports/weekly_sales.py", "ts": ts(50)],
                ["r": "tool", "name": "Bash", "short": "Bash", "detail": "python reports/weekly_sales.py --week last", "ts": ts(45)],
                ["r": "file", "files": sent, "t": "Last week's report", "ts": ts(43)],
                ["r": "asst", "t": "The script is written and last week's report is above.\n\n- Revenue by day, with the week before for comparison\n- Top 10 products\n- Refund rate\n\nOne thing to decide: should it **email the report each Monday**, or just **save it to the shared folder**?", "ts": ts(42)],
            ],
            "local_demo-4": [
                ["r": "user", "t": "Upgrade the dependencies and tell me if anything breaks.", "ts": ts(3000)],
                ["r": "tool", "name": "Bash", "short": "Bash", "detail": "npm outdated", "ts": ts(2990)],
                ["r": "asst", "t": "12 packages upgraded. Tests pass and there were no breaking changes.", "ts": ts(2900)],
            ],
        ]
    }

    private func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
    private func jsonArray(_ o: [[String: Any]]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
    private func index(_ id: String) -> Int? { sessions.firstIndex { $0["id"] as? String == id } }

    private func append(_ id: String, _ m: [String: Any], working: Bool? = nil, summary: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        messages[id, default: []].append(m)
        guard let i = index(id) else { return }
        sessions[i]["activity"] = ms(0); sessions[i]["lastMessageAt"] = ms(0)
        if let working { sessions[i]["working"] = working }
        if working == true { sessions[i]["stopped"] = nil; sessions[i]["needsAction"] = "" }
        if let summary { sessions[i]["summary"] = summary }
    }

    // Claude "answers" a few seconds later, like a real turn finishing.
    private func answerLater(_ id: String, _ text: String) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self else { return }
            self.append(id, ["r": "tool", "name": "Read", "short": "Read", "detail": "demo", "ts": self.ts(0)])
            self.append(id, ["r": "asst", "t": text, "ts": self.ts(0)], working: false, summary: "Demo reply")
            self.lock.lock()
            if let i = self.index(id) { self.sessions[i]["needsAction"] = "" }
            self.lock.unlock()
        }
    }

    func respond(_ req: URLRequest) -> (Data, Int) {
        let path = req.url?.path ?? ""
        let post = (req.httpMethod ?? "GET") == "POST"
        let body = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let parts = path.split(separator: "/").map(String.init)   // api, sessions, id, action...

        if path == "/api/sessions" { lock.lock(); defer { lock.unlock() }; return (jsonArray(sessions), 200) }
        let asked = req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true)?.queryItems } ?? []
        func item(_ k: String) -> String { asked.first { $0.name == k }?.value ?? "" }
        if path == "/api/search" {
            lock.lock(); defer { lock.unlock() }
            let words = item("q").split(separator: " ").map(String.init)
            var hits: [[String: Any]] = [], totals = [0, 0, 0]
            for s in sessions {
                let id = s["id"] as? String ?? ""
                let found = (messages[id] ?? []).filter { m in
                    guard let t = m["t"] as? String, !words.isEmpty else { return false }
                    return words.allSatisfy { t.localizedCaseInsensitiveContains($0) }
                }
                guard let m = found.last, let t = m["t"] as? String else { continue }
                totals[s["archived"] as? Bool == true ? 2 : 0] += 1
                let line = String(t.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "\n", with: " ").prefix(180)) as NSString
                let marks = words.map { line.range(of: $0, options: .caseInsensitive) }.filter { $0.location != NSNotFound }.sorted { $0.location < $1.location }
                hits.append(["id": id, "ts": m["ts"] ?? "", "r": m["r"] ?? "", "count": found.count, "text": line, "marks": marks.map { [$0.location, $0.length] },
                             "near": marks.first?.location ?? 0, "found": marks.map { line.substring(with: $0) }])
            }
            return (json(["hits": hits, "totals": totals, "left": 0]), 200)
        }
        if path == "/api/models" {
            let efforts: [[String: Any]] = [["id": "low", "name": "Low"], ["id": "medium", "name": "Medium", "badge": "Recommended"], ["id": "high", "name": "High"]]
            return (jsonArray([["id": "claude-opus-5-5", "name": "Opus 5.5", "section": "main", "efforts": efforts, "defaultEffort": "medium", "fast": true],
                          ["id": "claude-sonnet-5-5", "name": "Sonnet 5.5", "section": "main", "efforts": efforts, "defaultEffort": "medium", "fast": false],
                          ["id": "claude-haiku-5-5", "name": "Haiku 5.5", "section": "main", "efforts": efforts, "defaultEffort": "low", "fast": false]]), 200)
        }
        if path == "/api/commands" {
            return (jsonArray([["name": "compact", "about": "Summarise the conversation so far to free up room", "kind": "command"],
                               ["name": "context", "about": "Show what is filling this session's memory", "kind": "command"],
                               ["name": "code-review", "about": "Review the current changes for bugs", "kind": "skill"],
                               ["name": "security-review", "about": "Security review of the pending changes", "kind": "skill"]]), 200)
        }
        if path == "/api/usage" {
            let reset = Self.iso.string(from: Date().addingTimeInterval(3 * 86400))
            let limit: [String: Any] = ["id": "seven_day", "name": "Weekly, all models", "pct": 38, "resetsAt": reset]
            return (json(["limits": [limit]]), 200)
        }
        // Claude signed out on the PC, for a look at it: launch with -demoLogin out (or soon, payment).
        if path == "/api/health" || path == "/api/login/open" {
            let want = UserDefaults.standard.string(forKey: "demoLogin") ?? "ok"
            if post { return (json(["ok": true, "none": true, "note": "This is the demo, so no PC is asked. With your own PC paired, Claude's sign-in page opens there."]), 200) }
            let login: [String: Any] = want == "ok" ? ["state": "ok", "page": false, "waiting": 0]
                : ["state": want == "soon" ? "soon" : "out", "why": want == "payment" ? "payment" : "expired", "page": false, "line": "demo", "waiting": want == "out" ? 2 : 0]
            return (json(["problems": want == "ok" ? [] : ["demo"], "login": login, "actions": ["suggest": ["status": want == "soon" ? "check" : "ok"]]]), 200)
        }
        if path == "/api/popups" { return (jsonArray([]), 200) }
        if path == "/api/upload" { return (json(["ok": true, "path": "C:\\Users\\you\\uploads\\photo.jpg", "size": 1]), 200) }
        if path == "/api/new", post {
            lock.lock()
            counter += 1
            let id = "local_demo-new-\(counter)"
            let text = (body["text"] as? String) ?? ""
            sessions.insert(["id": id, "title": String(text.prefix(40)), "project": "demo", "archived": false, "created": ms(0), "activity": ms(0), "lastMessageAt": ms(0),
                             "model": "claude-opus-5-5", "effort": "medium", "summary": "", "needsAction": "", "working": true], at: 0)
            messages[id] = [["r": "user", "t": text, "ts": ts(0)]]
            lock.unlock()
            answerLater(id, "This is the demo, so no session was started on a PC. With your own PC paired, a new Claude Code session opens there and its replies show up here.")
            return (json(["ok": true, "id": id]), 200)
        }
        if parts.count >= 3, parts[0] == "api", parts[1] == "sessions" {
            let id = parts[2]
            let action = parts.count > 3 ? parts[3] : ""
            lock.lock()
            guard let i = index(id) else { lock.unlock(); return (json(["error": "not found"]), 404) }
            let s = sessions[i], msgs = messages[id] ?? []
            lock.unlock()
            switch action {
            case "":
                var out: [String: Any] = ["session": s, "total": msgs.count, "messages": msgs, "queue": [Any]()]
                let at = item("at")
                if !at.isEmpty, let i = msgs.firstIndex(where: { $0["ts"] as? String == at }) { out["at"] = i }
                return (json(out), 200)
            case "suggest":
                return (json(["text": id == "local_demo-3" ? "Email it each Monday at 8am." : id == "local_demo-1" ? "Push it and open a pull request." : ""]), 200)
            case "img", "file":
                return (Self.picture(parts.last ?? ""), 200)
            case "type":
                append(id, ["r": "user", "t": (body["text"] as? String) ?? "", "ts": ts(0)], working: true)
                answerLater(id, "This is the demo, so your message was not sent to a PC. With your own PC paired, it is typed into this session in the Claude desktop app and the reply appears here.")
                return (json(["ok": true]), 200)
            case "archive", "unarchive":
                lock.lock(); sessions[i]["archived"] = action == "archive"; lock.unlock()
                return (json(["ok": true]), 200)
            case "stop":
                lock.lock(); sessions[i]["working"] = false; lock.unlock()
                return (json(["ok": true]), 200)
            default:
                return (json(["ok": true]), 200)
            }
        }
        return (json(["ok": true]), 200)
    }

    // A drawn stand-in for a screenshot or a chart.
    private static func picture(_ key: String) -> Data {
        let size = CGSize(width: 900, height: 520)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let chart = key.hasPrefix("f")
        return UIGraphicsImageRenderer(size: size, format: fmt).pngData { ctx in
            UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let title = chart ? "Weekly sales (sample data)" : "npm test: 14 passed, 0 failed (sample)"
            (title as NSString).draw(at: CGPoint(x: 36, y: 30), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.white])
            let values: [CGFloat] = chart ? [0.45, 0.6, 0.52, 0.8, 0.72, 0.95, 0.66] : [1, 1, 1, 1, 1, 1, 1]
            for (i, v) in values.enumerated() {
                let h = v * 320
                UIColor(red: 0.85, green: 0.47, blue: 0.34, alpha: chart ? 1 : 0.55).setFill()
                UIBezierPath(roundedRect: CGRect(x: 60 + CGFloat(i) * 115, y: 470 - h, width: 80, height: h), cornerRadius: 8).fill()
            }
        }
    }
}
