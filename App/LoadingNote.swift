import SwiftUI

// A first load, step by step: asking, waiting, how much has arrived, and whether it has stopped.
struct LoadingNote: View {
    let watch: LoadWatch
    let title: String
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { c in
            let l = watch.look(c.date)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if l?.stalled == true { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) } else { ProgressView().controlSize(.small) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.medium))
                        Text(l?.line ?? "Asking your PC…").foregroundStyle(l?.stalled == true ? Color.orange : .secondary)
                        if let more = l?.more { Text(more).foregroundStyle(.secondary) }
                    }
                }
                if let part = l?.part { ProgressView(value: part) }
                if let l, l.stalled || l.waited > 12 {
                    Button("Try again now") { watch.again() }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            .font(.footnote).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Over a screen that already shows something: says so when it has stopped being up to date.
struct StaleNote: View {
    let watch: LoadWatch
    var kept = false       // the screen shows what the phone had saved
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { c in
            if let l = watch.look(c.date), let old = l.sinceUpdate ?? (kept ? l.waited + 13 : nil), old > 15 {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kept ? "Saved messages. Getting the new ones" : "Not updated for \(old < 90 ? "\(Int(old)) s" : "\(Int(old / 60)) min")").font(.footnote.weight(.medium))
                        Text(l.line).font(.caption).foregroundStyle(.secondary)
                        if let more = l.more { Text(more).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Button("Retry") { watch.again() }.font(.footnote.weight(.semibold)).buttonStyle(.borderless)
                }
                .monospacedDigit()
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12)
            }
        }
    }
}
