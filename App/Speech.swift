import AVFoundation
import SwiftUI

// Reads a message out loud (hold a message -> Read aloud). One message at a time; Stop ends it.
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    @Published var speakingKey: String?
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ key: String, _ text: String) {
        if speakingKey == key { stop(); return }
        stop()
        // Plays through the speaker even with the silent switch on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let u = AVSpeechUtterance(string: Self.plain(text))
        u.voice = AVSpeechSynthesisVoice(language: "en-AU") ?? AVSpeechSynthesisVoice(language: "en-GB")
        speakingKey = key
        synth.speak(u)
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speakingKey = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.speakingKey = nil; try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    // Markdown read as words: no #, *, backticks, table pipes or link targets.
    static func plain(_ md: String) -> String {
        var s = md
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " (code block) ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*(#+|>|[-*+]|\\|?\\s*:?-{3,}.*)\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*_`|]", with: " ", options: .regularExpression)
        return s
    }
}

// Hold a message: Copy, Read aloud, Select text, Share.
struct MessageMenu: ViewModifier {
    let key: String
    let text: String
    @ObservedObject private var speaker = Speaker.shared
    @State private var selecting = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button { speaker.toggle(key, text) } label: {
                    speaker.speakingKey == key ? Label("Stop reading", systemImage: "stop.circle") : Label("Read aloud", systemImage: "speaker.wave.2")
                }
                Button { selecting = true } label: { Label("Select text", systemImage: "selection.pin.in.out") }
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            .sheet(isPresented: $selecting) {
                NavigationStack {
                    ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                        .background(Theme.bg)
                        .navigationTitle("Select text").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selecting = false } } }
                }
            }
            .overlay(alignment: .topTrailing) {
                if speaker.speakingKey == key {
                    Button { speaker.stop() } label: {
                        Label("Stop", systemImage: "stop.circle.fill").font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4).background(Theme.card, in: Capsule())
                    }.offset(y: -10)
                }
            }
    }
}

extension View {
    func messageMenu(key: String, text: String) -> some View { modifier(MessageMenu(key: key, text: text)) }
}
