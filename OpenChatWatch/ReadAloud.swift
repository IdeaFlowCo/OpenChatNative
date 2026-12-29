import AVFoundation

/// Reads a draft out loud. Starting speech can block for a long time, so it never runs on the main
/// thread: the words and the Send button must appear even when there is no sound.
final class ReadAloud: @unchecked Sendable {
    static let shared = ReadAloud()
    private let queue = DispatchQueue(label: "read-aloud", qos: .userInitiated)
    private lazy var voice = AVSpeechSynthesizer() // Only touched on `queue`.

    func say(_ words: String) { queue.async { self.voice.speak(AVSpeechUtterance(string: words)) } }
    func stop() { queue.async { self.voice.stopSpeaking(at: .immediate) } }
}
