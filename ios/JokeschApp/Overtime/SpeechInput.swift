import AVFoundation
import Observation
import Speech

/// Wandelt Sprache in Text um (Deutsch). Wenn das iPhone es kann, läuft die Erkennung nur auf dem Gerät.
@MainActor
@Observable
final class SpeechInput {
    var text = ""
    private(set) var isListening = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    /// Zählt Aufnahmen, damit späte Ergebnisse einer alten Aufnahme ignoriert werden
    @ObservationIgnored private var session = 0

    func toggle() {
        if isListening { stop() } else { Task { await start() } }
    }

    private func start() async {
        errorMessage = nil
        session += 1
        let current = session
        guard await Self.speechAllowed(), await AVAudioApplication.requestRecordPermission() else {
            errorMessage = "Bitte erlaube Mikrofon und Spracherkennung in den iPhone-Einstellungen unter „Jokesch“."
            return
        }
        // Während der Abfrage geschlossen oder erneut gestartet
        guard current == session, !isListening else { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE")), recognizer.isAvailable else {
            errorMessage = "Die Spracherkennung ist gerade nicht verfügbar. Du kannst den Satz auch eintippen."
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                errorMessage = "Es ist kein Mikrofon verfügbar."
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            self.request = request
            Self.feed(request, from: input, format: format)
            engine.prepare()
            try engine.start()
            text = ""
            isListening = true
            task = Self.recognize(request, with: recognizer) { [weak self] heard, finished, failed in
                Task { @MainActor in self?.received(heard, finished: finished, failed: failed, session: current) }
            }
        } catch {
            stopAudio()
            errorMessage = "Die Aufnahme konnte nicht starten. Du kannst den Satz auch eintippen."
        }
    }

    private func received(_ heard: String?, finished: Bool, failed: Bool, session: Int) {
        guard session == self.session else { return }
        if let heard, !heard.isEmpty { text = heard }
        guard finished || failed else { return }
        if failed && isListening && text.isEmpty { errorMessage = "Ich habe nichts verstanden. Bitte versuche es noch einmal." }
        stopAudio()
    }

    /// Aufnahme beenden; das letzte Ergebnis kommt noch nach.
    func stop() {
        request?.endAudio()
        stopAudio()
    }

    /// Alles verwerfen, z. B. beim Schließen
    func cancel() {
        session += 1
        task?.cancel()
        task = nil
        stopAudio()
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // Die Rückrufe kommen auf Hintergrund-Threads, daher außerhalb des Hauptthreads angelegt.

    nonisolated private static func speechAllowed() async -> Bool {
        await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    nonisolated private static func feed(_ request: SFSpeechAudioBufferRecognitionRequest, from input: AVAudioInputNode, format: AVAudioFormat) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func recognize(_ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer,
                                              onResult: @escaping @Sendable (String?, Bool, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onResult(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }
}
