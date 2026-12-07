import Foundation

/// What the call AI needs from a live speech-to-speech engine, so OpenAI
/// Realtime and Gemini Live can be swapped in settings.
protocol VoiceAISession: AnyObject {
    var onAudio: ((Data) -> Void)? { get set }          // 24 kHz PCM16
    var onHeard: ((String) -> Void)? { get set }        // what came in
    var onSaid: ((String) -> Void)? { get set }         // what the AI said
    var onSpeechStarted: (() -> Void)? { get set }
    /// They stopped talking and the AI is about to answer (not every engine reports it).
    var onSpeechStopped: (() -> Void)? { get set }
    /// Name used in the timing log ("in", "out", "agent").
    var tag: String { get set }
    /// Word-by-word pieces while someone is still talking (for live captions).
    var onHeardDelta: ((String) -> Void)? { get set }
    var onSaidDelta: ((String) -> Void)? { get set }
    /// Fired when a turn emitted via `onHeard` will NOT produce a matching `onSaid`
    /// (e.g. MT error or empty translation), so FIFO caption queues stay synchronized.
    var onTurnSkipped: (() -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    func appendAudio8k(_ pcm: Data)
    func appendAudio24k(_ pcm: Data)
    func requestResponse(_ extra: String?)
    func updateInstructions(_ text: String)
    /// Silently injects conversational context (e.g. what the other party just said)
    /// without triggering a spoken response, helping disambiguate accents and slang.
    func addContextNote(_ text: String)
    /// Toggles "long-sentence cleanup" mode (like Doubao voice input):
    /// holds back premature cutoffs while true, then organizes & translates the full
    /// explanation in one smooth turn when released (false).
    func setLongUtteranceHold(_ active: Bool)
    func close()
}

extension VoiceAISession {
    func appendAudio24k(_ pcm: Data) {
        appendAudio8k(PCM.down3(pcm))
    }
    func addContextNote(_ text: String) {}
    func setLongUtteranceHold(_ active: Bool) {}
}

extension RealtimeVoiceSession: VoiceAISession {}

/// One Gemini Live conversation over its WebSocket (BidiGenerateContent).
/// Audio goes in at 16 kHz and comes back at 24 kHz.
final class GeminiLiveSession: NSObject, VoiceAISession, @unchecked Sendable {
    var onAudio: ((Data) -> Void)?
    var onHeard: ((String) -> Void)?
    var onSaid: ((String) -> Void)?
    var onSpeechStarted: (() -> Void)?
    var onSpeechStopped: (() -> Void)?
    var tag = ""
    var onHeardDelta: ((String) -> Void)?
    var onSaidDelta: ((String) -> Void)?
    var onTurnSkipped: (() -> Void)?
    var onError: ((String) -> Void)?

    private struct ConnectParams {
        let key: String
        let model: String
        let voice: String
        let instructions: String
        let interrupt: Bool
        let eagerness: String
    }

    private var task: URLSessionWebSocketTask?
    private let queue = DispatchQueue(label: "djonehub.ai.gemini")
    private var pending = Data()
    private var pending24k = Data()
    private var closed = false
    private var ready = false
    private var connectionGen: UInt64 = 0
    private var connectParams: ConnectParams?
    private var queuedTurn: [String: Any]?
    private var queuedNotes: [[String: Any]] = []
    private var heardText = ""
    private var saidText = ""
    private var heardThisTurn = false
    private var leftover = Data()
    private var saidFlushGen: UInt64 = 0
    private var goAwayReconnecting = false

    func connect(key: String, model: String, voice: String, instructions: String,
                 interrupt: Bool, eagerness: String) {
        let params = ConnectParams(
            key: key.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model,
            voice: voice,
            instructions: instructions,
            interrupt: interrupt,
            eagerness: eagerness
        )
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.connectParams = params
            self.openSocketOnQueue(params)
        }
    }

    private func openSocketOnQueue(_ params: ConnectParams) {
        guard let url = URL(string:
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent") else {
            onError?("Gemini 地址无效")
            return
        }
        connectionGen &+= 1
        let gen = connectionGen
        ready = false
        leftover.removeAll(keepingCapacity: true)

        // Pass API key via HTTP header, never in `?key=` URL query string.
        var request = URLRequest(url: url)
        request.setValue(params.key, forHTTPHeaderField: "x-goog-api-key")
        let task = URLSession.shared.webSocketTask(with: request)
        self.task = task
        task.resume()
        let silence: Int
        switch params.eagerness {
        case "low": silence = 900
        case "medium": silence = 600
        default: silence = 350
        }
        let setup: [String: Any] = [
            "setup": [
                "model": params.model.hasPrefix("models/") ? params.model : "models/\(params.model)",
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": params.voice]]],
                ] as [String: Any],
                "systemInstruction": ["parts": [["text": params.instructions]]],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "startOfSpeechSensitivity": "START_SENSITIVITY_HIGH",
                        "endOfSpeechSensitivity": params.eagerness == "low" ? "END_SENSITIVITY_LOW" : "END_SENSITIVITY_HIGH",
                        "prefixPaddingMs": 80,
                        "silenceDurationMs": silence,
                    ] as [String: Any],
                    "activityHandling": params.interrupt ? "START_OF_ACTIVITY_INTERRUPTS" : "NO_INTERRUPTION",
                ] as [String: Any],
            ] as [String: Any],
        ]
        AICallLog.write("\(tag) gemini: connecting \(params.model)")
        send(setup, gen: gen)
        receive(gen: gen)
        // Don't wait forever for setupComplete.
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, !self.closed, self.connectionGen == gen, !self.ready else { return }
            AICallLog.write("\(self.tag) gemini: no setupComplete after 6s, going ahead")
            self.becomeReady()
        }
    }

    func appendAudio8k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.pending.append(pcm)
            guard self.pending.count >= 960 else { return }
            let usable = self.pending.count & ~1
            guard usable > 0 else { return }
            let slice = Data(self.pending.prefix(usable))
            self.pending.removeFirst(usable)
            let chunk = Self.up2(slice)
            self.send(["realtimeInput": ["audio": [
                "data": chunk.base64EncodedString(),
                "mimeType": "audio/pcm;rate=16000",
            ]]], gen: self.connectionGen)
        }
    }

    /// 24 kHz wideband mic audio -> 16 kHz directly (3:2), preserving clarity above 4 kHz.
    func appendAudio24k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.pending24k.append(pcm)
            guard self.pending24k.count >= 2_880 else { return }
            // Slice exact multiple of 6 bytes (3 samples @ 24 kHz -> 2 samples @ 16 kHz)
            // keeping remainder in pending24k so no samples are dropped.
            let usable = (self.pending24k.count / 6) * 6
            guard usable >= 6 else { return }
            let slice = Data(self.pending24k.prefix(usable))
            self.pending24k.removeFirst(usable)
            let chunk = Self.down24to16(slice)
            self.send(["realtimeInput": ["audio": [
                "data": chunk.base64EncodedString(),
                "mimeType": "audio/pcm;rate=16000",
            ]]], gen: self.connectionGen)
        }
    }

    func requestResponse(_ extra: String?) {
        let text = extra ?? "Please respond now."
        let turn: [String: Any] = ["clientContent": [
            "turns": [["role": "user", "parts": [["text": "(Note from the app, not the caller) " + text]]]],
            "turnComplete": true,
        ] as [String: Any]]
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            if self.ready { self.send(turn, gen: self.connectionGen) } else { self.queuedTurn = turn }
        }
    }

    /// Gemini Live can't change its system instruction mid-session, so the
    /// change is added to the conversation as a note without asking for a reply.
    func updateInstructions(_ text: String) {
        let note: [String: Any] = ["clientContent": [
            "turns": [["role": "user", "parts": [["text": "(Updated instructions from the app — follow these from now on, don't reply to this note)\n" + text]]]],
            "turnComplete": false,
        ] as [String: Any]]
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            if let p = self.connectParams {
                self.connectParams = ConnectParams(
                    key: p.key, model: p.model, voice: p.voice,
                    instructions: text, interrupt: p.interrupt, eagerness: p.eagerness
                )
            }
            if self.ready { self.send(note, gen: self.connectionGen) } else { self.queuedNotes.append(note) }
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            self.closed = true
            self.ready = false
            self.connectionGen &+= 1
            self.saidFlushGen &+= 1
            self.flushHeard()
            self.flushSaid()
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
        }
    }

    // MARK: -

    private func becomeReady() {
        guard !ready else { return }
        ready = true
        goAwayReconnecting = false
        let gen = connectionGen
        queuedNotes.forEach { send($0, gen: gen) }
        queuedNotes = []
        if let t = queuedTurn { queuedTurn = nil; send(t, gen: gen) }
    }

    private func send(_ event: [String: Any], gen: UInt64) {
        guard !closed, connectionGen == gen,
              let data = try? JSONSerialization.data(withJSONObject: event),
              let text = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(text)) { [weak self] error in
            guard let error, let self else { return }
            self.queue.async {
                guard !self.closed, self.connectionGen == gen else { return }
                self.onError?("Gemini 连接断开：\(error.localizedDescription)")
            }
        }
    }

    private func receive(gen: UInt64) {
        let currentTask = task
        currentTask?.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.closed, self.connectionGen == gen else { return }
                switch result {
                case .failure(let error):
                    let reason = currentTask?.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    self.closed = true
                    self.ready = false
                    self.flushHeard()
                    self.flushSaid()
                    self.task?.cancel(with: .normalClosure, reason: nil)
                    self.task = nil
                    AICallLog.write("\(self.tag) gemini: closed \(error.localizedDescription) \(reason)")
                    self.onError?("Gemini 连接失败：\(reason.isEmpty ? error.localizedDescription : reason)")
                case .success(let message):
                    switch message {
                    case .string(let text): self.handle(Data(text.utf8))
                    case .data(let data): self.handle(data)
                    @unknown default: break
                    }
                    self.receive(gen: gen)
                }
            }
        }
    }

    /// Runs strictly on `queue`.
    private func handle(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if event["setupComplete"] != nil {
            AICallLog.write("\(tag) gemini: setupComplete")
            becomeReady()
            return
        }
        if let goAway = event["goAway"] {
            AICallLog.write("\(tag) gemini: goAway \(goAway) — reconnecting seamlessly")
            if !goAwayReconnecting, let params = connectParams {
                goAwayReconnecting = true
                flushHeard()
                flushSaid()
                let oldTask = task
                task = nil
                openSocketOnQueue(params)
                oldTask?.cancel(with: .normalClosure, reason: nil)
            }
            return
        }
        guard let content = event["serverContent"] as? [String: Any] else { return }

        if let input = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !input.isEmpty {
            if !heardThisTurn {
                heardThisTurn = true
                onSpeechStarted?()
            }
            heardText += input
            onHeardDelta?(input)
        }
        if content["interrupted"] as? Bool == true {
            AICallLog.write("\(tag) gemini: interrupted")
            saidFlushGen &+= 1
            onSpeechStarted?()
            flushSaid()
        }
        if let turn = content["modelTurn"] as? [String: Any],
           let parts = turn["parts"] as? [[String: Any]] {
            saidFlushGen &+= 1
            flushHeard()
            for part in parts {
                guard let inline = part["inlineData"] as? [String: Any],
                      let b64 = inline["data"] as? String,
                      var pcm = Data(base64Encoded: b64) else { continue }
                if !leftover.isEmpty { pcm = leftover + pcm; leftover.removeAll() }
                if pcm.count % 2 == 1 { leftover = pcm.suffix(1); pcm.removeLast() }
                onAudio?(pcm)
            }
        }
        if let output = (content["outputTranscription"] as? [String: Any])?["text"] as? String {
            saidText += output
            if !output.isEmpty { onSaidDelta?(output) }
        }
        let isTurnComplete = content["turnComplete"] as? Bool == true
        let isGenComplete = content["generationComplete"] as? Bool == true
        if isTurnComplete {
            saidFlushGen &+= 1
            flushHeard()
            flushSaid()
        } else if isGenComplete {
            // Avoid double-flushing when Gemini sends generationComplete right before
            // turnComplete; only flush after a brief grace window if turnComplete doesn't follow.
            flushHeard()
            saidFlushGen &+= 1
            let gen = saidFlushGen
            queue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.closed, self.saidFlushGen == gen else { return }
                self.flushSaid()
            }
        }
    }

    private func flushHeard() {
        let wasSpeaking = heardThisTurn
        let text = heardText.trimmingCharacters(in: .whitespacesAndNewlines)
        heardText = ""
        heardThisTurn = false
        if wasSpeaking { onSpeechStopped?() }
        if !text.isEmpty { onHeard?(text) }
    }

    private func flushSaid() {
        let text = saidText.trimmingCharacters(in: .whitespacesAndNewlines)
        saidText = ""
        if !text.isEmpty { onSaid?(text) }
    }

    /// 8 kHz -> 16 kHz, linear interpolation.
    static func up2(_ data: Data) -> Data {
        let n = data.count / 2
        guard n > 0 else { return Data() }
        var out = [Int16](repeating: 0, count: n * 2)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n {
                let a = Int(Int16(littleEndian: s[i]))
                let b = i + 1 < n ? Int(Int16(littleEndian: s[i + 1])) : a
                out[i * 2] = Int16(a)
                out[i * 2 + 1] = Int16((a + b) / 2)
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    /// 24 kHz -> 16 kHz (3 samples -> 2 samples, linear).
    static func down24to16(_ data: Data) -> Data {
        let n = data.count / 2
        let groups = n / 3
        guard groups > 0 else { return Data() }
        var out = [Int16](repeating: 0, count: groups * 2)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for g in 0 ..< groups {
                let i = g * 3
                let s0 = Int(Int16(littleEndian: s[i]))
                let s1 = Int(Int16(littleEndian: s[i + 1]))
                let s2 = Int(Int16(littleEndian: s[i + 2]))
                out[g * 2] = Int16(s0)
                out[g * 2 + 1] = Int16((s1 + s2) / 2)
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    /// Text model call for captions, language detection and summaries.
    static func generate(key: String, model: String, prompt: String) async throws -> String {
        guard let url = URL(string:
            "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw URLError(.badServerResponse)
        }
        return parts.compactMap { $0["text"] as? String }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
