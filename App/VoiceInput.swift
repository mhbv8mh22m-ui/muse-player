import AVFoundation
import SwiftUI
#if !os(tvOS)
import Speech

/// Push-to-talk voice input for the AI assistant (zh-CN).
@MainActor
final class VoiceInput: ObservableObject {
    @Published var transcript = ""
    @Published var listening = false

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()

    func toggle(onFinish: @escaping (String) -> Void) {
        if listening {
            stop()
            if !transcript.isEmpty { onFinish(transcript) }
        } else {
            start()
        }
    }

    private func start() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else { return }
            Task { @MainActor in self?.begin() }
        }
    }

    private func begin() {
        WakeWordListener.shared.suspend()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(
            .record, mode: .measurement, options: .duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        transcript = ""
        listening = true

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try? engine.start()

        task = recognizer?.recognitionTask(with: request) { [weak self] result, _ in
            guard let result else { return }
            Task { @MainActor in
                self?.transcript = result.bestTranscription.formattedString
            }
        }
    }

    private func stop() {
        WakeWordListener.shared.resume()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        listening = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
    }
}

#else
/// tvOS has no Speech framework; voice input is iPhone/Mac only.
@MainActor
final class VoiceInput: ObservableObject {
    @Published var transcript = ""
    @Published var listening = false
    func toggle(onFinish: @escaping (String) -> Void) {}
}
#endif
