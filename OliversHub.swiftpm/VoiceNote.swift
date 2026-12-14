import Foundation
import Speech
import AVFoundation

/// Tale til tekst på norsk, for hurtignotater.
@MainActor
final class VoiceNote: ObservableObject {
    @Published var recording = false
    @Published var transcript = ""
    @Published var problem: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "nb-NO"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func start() async {
        problem = nil; transcript = ""
        let speechOK = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let micOK = await AVAudioApplication.requestRecordPermission()
        guard speechOK, micOK else { problem = "Gi tilgang til mikrofon og talegjenkjenning i Innstillinger."; return }
        guard let recognizer, recognizer.isAvailable else { problem = "Talegjenkjenning er ikke tilgjengelig nå."; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buf, _ in
                req.append(buf)
            }
            engine.prepare()
            try engine.start()
            recording = true
            task = recognizer.recognitionTask(with: req) { [weak self] result, _ in
                guard let text = result?.bestTranscription.formattedString else { return }
                Task { @MainActor in self?.transcript = text }
            }
        } catch {
            problem = "Kunne ikke starte opptak."
            stopEngine()
        }
    }

    /// Stopper og gir tilbake teksten.
    func stop() async -> String {
        request?.endAudio()
        stopEngine()
        try? await Task.sleep(for: .milliseconds(600))   // la siste ord komme med
        task?.finish(); task = nil; request = nil
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stopEngine() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        recording = false
    }
}
