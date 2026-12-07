import Foundation

/// Ultra-fast 3-stage streaming translation pipeline:
///   1. Streaming STT:
///      - Soniox `stt-rt-v6` (best for heavy Chinese regional accents, English
///        multi-accent/slang & telephony audio; supports semantic endpointing,
///        custom glossary context, `agent_text` echo/context sync, and manual
///        `finalize` for Doubao-style long-sentence cleanup!)
///      - Deepgram Nova-3 (optional alternative with domain `keyterm` boost)
///      - OpenAI Realtime Transcription (`gpt-4o-transcribe`, zero extra key)
///   2. Streaming Intent Cleanup + Idiomatic MT: `gpt-5.4-nano` (or custom
///      Groq/Cerebras OpenAI-compatible fast API) organizing accented/rambling
///      speech into clear intent and translating clause-by-clause.
///   3. Streaming Lifelike TTS: Cartesia Sonic, ElevenLabs Flash v2.5, or OpenAI
///      `gpt-4o-mini-tts` (24 kHz PCM16 streamed as bytes arrive).
final class FastCascadeSession: NSObject, VoiceAISession, @unchecked Sendable {
    enum STTBackend: String, Sendable {
        case soniox
        case deepgram
        case openai
    }

    struct Config: Sendable {
        var sourceLangName: String       // e.g. "Mandarin Chinese" or "English"
        var sourceLangCode: String?      // e.g. "zh" or "en" (nil = auto)
        var targetLangName: String       // e.g. "English" or "Simplified Chinese"
        var targetLangCode: String       // e.g. "en" or "zh"
        var ownerName: String
        var glossary: String             // custom names, terms, or accent hints
        var transcriptionPrompt: String  // bias prompt for OpenAI / Soniox context
        var vadPrefixMs: Int
        var vadSilenceMs: Int
        var noiseReduction: String       // "near_field" or "far_field"

        // OpenAI base/key (used as zero-extra-key fallback for STT, MT, TTS)
        var openAIBase: String
        var openAIKey: String
        var openAIVoice: String

        // Stage 1 STT selection & keys
        var sttProvider: String          // "soniox" | "deepgram" | "openai"
        var sonioxKey: String
        var sonioxModel: String          // default "stt-rt-v6"
        var deepgramKey: String
        var deepgramModel: String        // default "nova-3"

        // Optional Stage 2: Fast MT override (e.g. Groq / Cerebras / gpt-5.4-nano)
        var mtBaseURL: String
        var mtKey: String
        var mtModel: String

        // Stage 3: TTS provider ("openai" | "fish" | "cartesia" | "elevenlabs")
        var ttsProvider: String
        var fishKey: String
        var fishModel: String
        var fishVoiceID: String
        var fishSpeechSpeed: Double = 0.95
        var cartesiaKey: String
        var cartesiaVoiceID: String
        var elevenLabsKey: String
        var elevenLabsVoiceID: String

        var resolvedSTT: STTBackend {
            let hasSoniox = !sonioxKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasDeepgram = !deepgramKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch sttProvider {
            case "soniox" where hasSoniox: return .soniox
            case "deepgram" where hasDeepgram: return .deepgram
            case "openai": return .openai
            default:
                if hasSoniox { return .soniox }
                if hasDeepgram { return .deepgram }
                return .openai
            }
        }
    }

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
    /// Non-fatal operational notice (e.g. Fish Audio HTTP 402 auto-fallback to free model or OpenAI TTS).
    var onWarning: ((String) -> Void)?

    private var config: Config
    private let sttBackend: STTBackend
    private let queue = DispatchQueue(label: "djonehub.ai.cascade")
    private var sttTask: URLSessionWebSocketTask?
    private var sttConnectionGen: UInt64 = 0
    private var keepaliveTimer: DispatchSourceTimer?
    private var closed = false
    private var sttReady = false
    private var pending24k = Data()
    private var pending8k = Data()

    // Sticky per-call TTS fallback state (protected by pipelineLock)
    private var fishModelOverride: String?
    private var fishDisabledForCall = false
    private var warnedKeys: Set<String> = []
    private var _pipelineClosed = false

    // Soniox state
    private var sonioxFinalBuffer = ""
    private var sonioxUtteranceActive = false
    private var sonioxFinalizeFallback: DispatchWorkItem?

    // Deepgram accumulator
    private var dgFinalBuffer = ""
    private var dgInterimActive = false

    // OpenAI STT accumulator
    private var oaiHeardDelta = ""

    // Doubao-style "hold long sentence -> organize intent -> translate" state
    private var longHoldActive = false
    private var longHoldBuffer = ""
    private var awaitingManualFin = false

    // Rolling 4-turn context for natural pronoun/reference translation
    private var recentPairs: [(src: String, dst: String)] = []
    // Recent context from the other party (cross-session sync)
    private var otherPartyContext: [String] = []

    // Strict FIFO serial execution for MT -> TTS so audio never overlaps
    private let pipelineLock = NSLock()
    private var utteranceQueue: [(text: String, longCleanup: Bool)] = []
    private var pipelineRunning = false
    private var activeTask: Task<Void, Never>?
    private var activeTTSTasks: [UUID: Task<Void, Never>] = [:]
    private var activeHTTPHandles: [UUID: ChunkedHTTPStreamHandle] = [:]

    private var isClosed: Bool {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return _pipelineClosed
    }

    /// 48 ms chunks at 24 kHz mono PCM16 (exact multiple of 6 bytes for 3:2 -> 16 kHz).
    private static let chunk24k = 2_304
    /// 40 ms chunks at 8 kHz mono PCM16.
    private static let chunk8k = 640

    init(config: Config) {
        self.config = config
        self.sttBackend = config.resolvedSTT
        super.init()
    }

    func connect() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            switch self.sttBackend {
            case .soniox: self.connectSoniox()
            case .deepgram: self.connectDeepgram()
            case .openai: self.connectOpenAISTT()
            }
        }
    }

    func setTargetLanguage(name: String, code: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.config.targetLangName = name
            self.config.targetLangCode = code
            AICallLog.write("\(self.tag) cascade: target → \(name) (\(code))")
        }
    }

    /// Updates inbound STT language lock mid-call (e.g. after switching customer language).
    /// Reconnects Soniox/Deepgram cleanly (ignoring old socket close error) or updates OpenAI STT live.
    func setSourceLanguage(name: String, code: String?) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            let changed = self.config.sourceLangName != name || self.config.sourceLangCode != code
            guard changed else { return }
            self.config.sourceLangName = name
            self.config.sourceLangCode = code
            AICallLog.write("\(self.tag) cascade: source → \(name) (\(code ?? "auto"))")
            switch self.sttBackend {
            case .openai:
                if self.sttReady {
                    self.sendOpenAISTTConfig()
                }
            case .soniox, .deepgram:
                self.keepaliveTimer?.cancel()
                self.keepaliveTimer = nil
                self.sonioxFinalizeFallback?.cancel()
                self.sonioxFinalizeFallback = nil
                self.sttReady = false
                self.sttConnectionGen &+= 1
                let oldTask = self.sttTask
                self.sttTask = nil
                oldTask?.cancel(with: .normalClosure, reason: nil)
                if self.sttBackend == .soniox {
                    self.connectSoniox()
                } else {
                    self.connectDeepgram()
                }
            }
        }
    }

    /// Allows prewarmed Fish Audio probes (e.g. 402 -> `s2.1-pro-free`) to steer this
    /// session before turn #1 so the user doesn't pay a redundant 402 round-trip.
    func setFishModelOverride(_ model: String) {
        let clean = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        pipelineLock.lock()
        fishModelOverride = clean
        pipelineLock.unlock()
    }

    private func disableFishForCall() {
        pipelineLock.lock()
        fishDisabledForCall = true
        pipelineLock.unlock()
    }

    private func currentFishFallbackState() -> (disabled: Bool, overrideModel: String?) {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return (fishDisabledForCall, fishModelOverride)
    }

    private func emitWarningOnce(key: String, message: String) {
        pipelineLock.lock()
        let fresh = warnedKeys.insert(key).inserted
        pipelineLock.unlock()
        guard fresh else { return }
        AICallLog.write("\(tag) cascade warning[\(key)]: \(message)")
        onWarning?(message)
    }

    func appendAudio8k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.sttReady else { return }
            self.pending8k.append(pcm)
            guard self.pending8k.count >= Self.chunk8k else { return }
            let raw8 = self.pending8k
            self.pending8k.removeAll(keepingCapacity: true)
            if self.sttBackend == .soniox {
                // Soniox native 16 kHz PCM16: exact 2x upsample from 8 kHz phone audio.
                self.sttTask?.send(.data(GeminiLiveSession.up2(raw8))) { _ in }
            } else {
                self.sendSTTAudio24k(PCM.up3(raw8))
            }
        }
    }

    func appendAudio24k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.sttReady else { return }
            self.pending24k.append(pcm)
            guard self.pending24k.count >= Self.chunk24k else { return }
            // Keep remainder in pending24k: Soniox 3:2 downsampling requires
            // exact multiples of 6 bytes (3 Int16 samples -> 2 Int16 samples).
            let usable = self.sttBackend == .soniox
                ? (self.pending24k.count / 6) * 6
                : (self.pending24k.count & ~1)
            guard usable > 0 else { return }
            let chunk = Data(self.pending24k.prefix(usable))
            self.pending24k.removeFirst(usable)
            if self.sttBackend == .soniox {
                // Soniox native 16 kHz PCM16: clean 3:2 downsample from 24 kHz mic audio.
                self.sttTask?.send(.data(GeminiLiveSession.down24to16(chunk))) { _ in }
            } else {
                self.sendSTTAudio24k(chunk)
            }
        }
    }

    func requestResponse(_ extra: String?) {}
    func updateInstructions(_ text: String) {}

    func addContextNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.otherPartyContext.append(trimmed)
            if self.otherPartyContext.count > 4 { self.otherPartyContext.removeFirst() }
            // Soniox stt-rt-v6 supports live `agent_text` input for both conversational
            // context disambiguation AND acoustic echo cancellation.
            if self.sttBackend == .soniox, self.sttReady, self.sonioxSupportsAgentText {
                let spoken = Self.extractSpokenFromContextNote(trimmed)
                if !spoken.isEmpty {
                    self.sendSTTJSON([
                        "type": "agent_text",
                        "text": spoken,
                        "end_of_segment": true,
                    ])
                }
            }
        }
    }

    func setLongUtteranceHold(_ active: Bool) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            if active {
                self.sonioxFinalizeFallback?.cancel()
                self.sonioxFinalizeFallback = nil
                self.awaitingManualFin = false
                self.longHoldActive = true
                // Keep anything already in-flight so no opening words are lost.
                if !self.sonioxFinalBuffer.isEmpty {
                    self.longHoldBuffer = Self.joinSegments(self.longHoldBuffer, self.sonioxFinalBuffer)
                    self.sonioxFinalBuffer = ""
                }
                if !self.dgFinalBuffer.isEmpty {
                    self.longHoldBuffer = Self.joinSegments(self.longHoldBuffer, self.dgFinalBuffer)
                    self.dgFinalBuffer = ""
                }
                AICallLog.write("\(self.tag) cascade: long-sentence hold ON")
            } else {
                self.longHoldActive = false
                AICallLog.write("\(self.tag) cascade: long-sentence hold OFF -> finalizing")
                if self.sttBackend == .soniox && self.sttReady {
                    self.awaitingManualFin = true
                    self.sendSTTJSON(["type": "finalize"])
                    let fallback = DispatchWorkItem { [weak self] in
                        guard let self, !self.closed, self.awaitingManualFin else { return }
                        self.awaitingManualFin = false
                        self.flushLongHoldBuffer()
                    }
                    self.sonioxFinalizeFallback = fallback
                    self.queue.asyncAfter(deadline: .now() + 0.85, execute: fallback)
                } else {
                    self.queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        self?.flushLongHoldBuffer()
                    }
                }
            }
        }
    }

    func close() {
        pipelineLock.lock()
        _pipelineClosed = true
        utteranceQueue.removeAll()
        let taskToCancel = activeTask
        activeTask = nil
        let ttsToCancel = Array(activeTTSTasks.values)
        activeTTSTasks.removeAll()
        let handlesToCancel = Array(activeHTTPHandles.values)
        activeHTTPHandles.removeAll()
        pipelineRunning = false
        pipelineLock.unlock()

        taskToCancel?.cancel()
        ttsToCancel.forEach { $0.cancel() }
        handlesToCancel.forEach { $0.cancel() }

        queue.async { [weak self] in
            self?.teardownSTTOnQueue(sendSonioxEOS: true)
        }
    }

    /// Runs strictly on `queue`. Always cancels timers and WebSocket unconditionally
    /// so error paths can never leak `keepaliveTimer`, `sonioxFinalizeFallback`, or `sttTask`.
    private func teardownSTTOnQueue(sendSonioxEOS: Bool) {
        closed = true
        sttReady = false
        sttConnectionGen &+= 1
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        sonioxFinalizeFallback?.cancel()
        sonioxFinalizeFallback = nil
        if let task = sttTask {
            sttTask = nil
            if sendSonioxEOS && sttBackend == .soniox {
                task.send(.data(Data())) { _ in }
            }
            task.cancel(with: .normalClosure, reason: nil)
        }
    }

    /// Triggered from STT error paths on `queue`: tears down all timers, sockets,
    /// and in-flight MT/TTS tasks before invoking `onError`.
    private func failSTTOnQueue(_ message: String) {
        guard !closed else { return }
        teardownSTTOnQueue(sendSonioxEOS: false)
        pipelineLock.lock()
        _pipelineClosed = true
        utteranceQueue.removeAll()
        let taskToCancel = activeTask
        activeTask = nil
        let ttsToCancel = Array(activeTTSTasks.values)
        activeTTSTasks.removeAll()
        let handlesToCancel = Array(activeHTTPHandles.values)
        activeHTTPHandles.removeAll()
        pipelineRunning = false
        pipelineLock.unlock()

        taskToCancel?.cancel()
        ttsToCancel.forEach { $0.cancel() }
        handlesToCancel.forEach { $0.cancel() }
        onError?(message)
    }

    // MARK: - Stage 1A: Soniox Real-Time STT (`stt-rt-v6`)

    private var sonioxSupportsAgentText: Bool {
        let m = config.sonioxModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return m.isEmpty || m.contains("v6") || m.contains("v7")
    }

    static func parseGlossaryTerms(_ glossary: String, ownerName: String = "") -> [String] {
        var terms: [String] = []
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !owner.isEmpty { terms.append(owner) }
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        for part in glossary.components(separatedBy: separators) {
            let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 && !terms.contains(clean) {
                terms.append(clean)
            }
        }
        return Array(terms.prefix(50))
    }

    static func buildSonioxStartConfig(
        model: String,
        sourceLangCode: String?,
        ownerName: String,
        glossary: String,
        transcriptionPrompt: String,
        vadSilenceMs: Int
    ) -> [String: Any] {
        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "stt-rt-v6"
            : model.trimmingCharacters(in: .whitespacesAndNewlines)
        // Soniox max_endpoint_delay_ms valid range: 500..3000 ms (semantic endpointing
        // usually fires earlier around 260-400 ms once intonation completes).
        let maxDelay = max(500, min(3000, vadSilenceMs <= 300 ? 500 : (vadSilenceMs <= 450 ? 750 : 1200)))
        var cfg: [String: Any] = [
            "model": resolvedModel,
            "audio_format": "pcm_s16le",
            "sample_rate": 16_000,
            "num_channels": 1,
            "enable_endpoint_detection": true,
            "max_endpoint_delay_ms": maxDelay,
        ]
        let lowerModel = resolvedModel.lowercased()
        if lowerModel.contains("v6") || lowerModel.contains("v7") {
            cfg["enable_agent_text_input"] = true
        }
        if let code = sourceLangCode, !code.isEmpty {
            cfg["language_hints"] = [code]
            cfg["language_hints_strict"] = true
        }
        var ctx: [String: Any] = [
            "general": [
                ["key": "domain", "value": "International business phone call"],
                ["key": "audio_source", "value": sourceLangCode == "zh" ? "Wideband microphone" : "8 kHz cellular telephone"],
            ],
        ]
        let terms = parseGlossaryTerms(glossary, ownerName: ownerName)
        if !terms.isEmpty { ctx["terms"] = terms }
        let promptClean = transcriptionPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !promptClean.isEmpty { ctx["text"] = promptClean }
        cfg["context"] = ctx
        return cfg
    }

    private func connectSoniox() {
        guard let url = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket") else {
            failSTTOnQueue("Soniox 地址无效")
            return
        }
        sttConnectionGen &+= 1
        let gen = sttConnectionGen
        var req = URLRequest(url: url)
        let cleanKey = config.sonioxKey.trimmingCharacters(in: .whitespacesAndNewlines)
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: req)
        sttTask = task
        task.resume()

        let startCfg = Self.buildSonioxStartConfig(
            model: config.sonioxModel,
            sourceLangCode: config.sourceLangCode,
            ownerName: config.ownerName,
            glossary: config.glossary,
            transcriptionPrompt: config.transcriptionPrompt,
            vadSilenceMs: config.vadSilenceMs
        )
        sendSTTJSON(startCfg)
        sttReady = true
        startSonioxKeepalive(gen: gen)
        let modelName = (startCfg["model"] as? String) ?? "stt-rt-v6"
        AICallLog.write("\(tag) cascade: Soniox connected (model=\(modelName) lang=\(config.sourceLangCode ?? "auto"))")
        receiveSTT(gen: gen)
    }

    private func startSonioxKeepalive(gen: UInt64) {
        keepaliveTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed, self.sttReady, self.sttConnectionGen == gen else { return }
            self.sendSTTJSON(["type": "keepalive"])
        }
        timer.resume()
        keepaliveTimer = timer
    }

    private func handleSonioxEvent(_ event: [String: Any]) {
        if let errMsg = event["error_message"] as? String, !errMsg.isEmpty {
            let code = (event["error_code"] as? Int).map { " (\($0))" } ?? ""
            AICallLog.write("\(tag) soniox error\(code): \(errMsg)")
            failSTTOnQueue("Soniox 识别出错\(code)：\(errMsg)")
            return
        }
        guard let tokens = event["tokens"] as? [[String: Any]], !tokens.isEmpty else { return }
        var sawEnd = false
        var sawFin = false
        for tok in tokens {
            let text = (tok["text"] as? String) ?? ""
            let isFinal = (tok["is_final"] as? Bool) == true
            if text == "<end>" {
                sawEnd = true
                continue
            }
            if text == "<fin>" {
                sawFin = true
                continue
            }
            guard !text.isEmpty else { continue }
            if !sonioxUtteranceActive && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sonioxUtteranceActive = true
                onSpeechStarted?()
            }
            if isFinal {
                sonioxFinalBuffer += text
                onHeardDelta?(text)
            }
        }
        if sawFin {
            sonioxFinalizeFallback?.cancel()
            sonioxFinalizeFallback = nil
            awaitingManualFin = false
            flushLongHoldBuffer()
        } else if sawEnd {
            if longHoldActive {
                let piece = sonioxFinalBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                sonioxFinalBuffer = ""
                if !piece.isEmpty {
                    longHoldBuffer = Self.joinSegments(longHoldBuffer, piece)
                }
            } else {
                commitSonioxUtterance()
            }
        }
    }

    private func commitSonioxUtterance() {
        let wasSpeaking = sonioxUtteranceActive
        let phrase = sonioxFinalBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        sonioxFinalBuffer = ""
        sonioxUtteranceActive = false
        if wasSpeaking { onSpeechStopped?() }
        guard !phrase.isEmpty else { return }
        onHeard?(phrase)
        enqueueUtterance(phrase, longCleanup: false)
    }

    private func flushLongHoldBuffer() {
        let wasSpeaking = sonioxUtteranceActive || dgInterimActive
        let trailing = sttBackend == .soniox ? sonioxFinalBuffer : (sttBackend == .deepgram ? dgFinalBuffer : oaiHeardDelta)
        sonioxFinalBuffer = ""
        dgFinalBuffer = ""
        oaiHeardDelta = ""
        sonioxUtteranceActive = false
        dgInterimActive = false
        let combined = Self.joinSegments(longHoldBuffer, trailing).trimmingCharacters(in: .whitespacesAndNewlines)
        longHoldBuffer = ""
        if wasSpeaking { onSpeechStopped?() }
        guard !combined.isEmpty else { return }
        onHeard?(combined)
        enqueueUtterance(combined, longCleanup: true)
    }

    /// Live validation of the user's Soniox API key and model availability.
    static func testSonioxConnection(key: String, model: String) async -> TranslateStreamSession.TestOutcome {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return .fail("还没填 Soniox API Key") }
        guard let url = URL(string: "https://api.soniox.com/v1/models") else { return .fail("Soniox 地址无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        let t0 = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            guard code == 200 else {
                if code == 401 || code == 403 { return .fail("Soniox API Key 无效或未开通（HTTP \(code)）") }
                return .fail("Soniox 接口返回 HTTP \(code)")
            }
            let wanted = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "stt-rt-v6" : model
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = json["models"] as? [[String: Any]] {
                let ids = models.compactMap { $0["id"] as? String }
                if !ids.isEmpty && !ids.contains(wanted) {
                    let rtModels = ids.filter { $0.contains("stt-rt") }
                    let hint = rtModels.isEmpty ? "" : "（可用实时模型：\(rtModels.prefix(3).joined(separator: ", "))）"
                    return .fail("Key 有效，但未找到模型 \(wanted)\(hint)")
                }
            }
            return .ok(ms)
        } catch {
            return .fail("连不上 Soniox：\(error.localizedDescription)")
        }
    }

    // MARK: - Stage 1B: Deepgram Nova-3 Streaming STT

    private func connectDeepgram() {
        let dgLang: String
        if let code = config.sourceLangCode {
            dgLang = code == "zh" ? "zh-CN" : code
        } else {
            dgLang = "multi"
        }
        let dgModel = config.deepgramModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "nova-3"
            : config.deepgramModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var comps = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        var items = [
            URLQueryItem(name: "model", value: dgModel),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "24000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "language", value: dgLang),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "interim_results", value: "true"),
            URLQueryItem(name: "endpointing", value: String(max(240, config.vadSilenceMs))),
            URLQueryItem(name: "utterance_end_ms", value: String(max(750, config.vadSilenceMs + 450))),
        ]
        for term in Self.parseGlossaryTerms(config.glossary, ownerName: config.ownerName).prefix(15) {
            items.append(URLQueryItem(name: "keyterm", value: term))
        }
        comps.queryItems = items
        guard let url = comps.url else { failSTTOnQueue("Deepgram 地址无效"); return }
        sttConnectionGen &+= 1
        let gen = sttConnectionGen
        var req = URLRequest(url: url)
        req.setValue("Token \(config.deepgramKey)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: req)
        sttTask = task
        task.resume()
        sttReady = true
        AICallLog.write("\(tag) cascade: Deepgram Nova-3 connected (lang=\(dgLang))")
        receiveSTT(gen: gen)
    }

    // MARK: - Stage 1C: OpenAI Realtime Transcription (zero extra key)

    private func connectOpenAISTT() {
        let wsBase = config.openAIBase
            .replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
        guard let url = URL(string: "\(wsBase)/v1/realtime?intent=transcription") else {
            failSTTOnQueue("AI 地址无效")
            return
        }
        sttConnectionGen &+= 1
        let gen = sttConnectionGen
        var req = URLRequest(url: url)
        req.setValue("Bearer \(config.openAIKey)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: req)
        sttTask = task
        task.resume()
        AICallLog.write("\(tag) cascade: OpenAI transcription connecting (lang=\(config.sourceLangCode ?? "auto"))")
        receiveSTT(gen: gen)
        queue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, !self.closed, self.sttConnectionGen == gen, !self.sttReady else { return }
            self.sendOpenAISTTConfig()
            self.sttReady = true
        }
    }

    private func sendOpenAISTTConfig() {
        var transcription: [String: Any] = ["model": "gpt-4o-transcribe"]
        if let code = config.sourceLangCode, !code.isEmpty {
            transcription["language"] = code
        }
        let prompt = config.transcriptionPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty {
            transcription["prompt"] = prompt
        }
        let session: [String: Any] = [
            "type": "transcription",
            "audio": [
                "input": [
                    "format": ["type": "audio/pcm", "rate": 24_000],
                    "transcription": transcription,
                    "noise_reduction": ["type": config.noiseReduction],
                    "turn_detection": [
                        "type": "server_vad",
                        "threshold": 0.5,
                        "prefix_padding_ms": config.vadPrefixMs,
                        "silence_duration_ms": config.vadSilenceMs,
                    ] as [String: Any],
                ] as [String: Any],
            ],
        ]
        sendSTTJSON(["type": "session.update", "session": session])
    }

    private func sendSTTAudio24k(_ pcm24: Data) {
        if sttBackend == .deepgram {
            sttTask?.send(.data(pcm24)) { _ in }
        } else {
            sendSTTJSON(["type": "input_audio_buffer.append", "audio": pcm24.base64EncodedString()])
        }
    }

    private func sendSTTJSON(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        let gen = sttConnectionGen
        sttTask?.send(.string(text)) { [weak self] err in
            guard let err, let self else { return }
            self.queue.async {
                guard !self.closed, self.sttConnectionGen == gen else { return }
                self.failSTTOnQueue("听写连接断开：\(err.localizedDescription)")
            }
        }
    }

    private func receiveSTT(gen: UInt64) {
        let currentTask = sttTask
        currentTask?.receive { [weak self] res in
            guard let self else { return }
            self.queue.async {
                guard !self.closed, self.sttConnectionGen == gen else { return }
                switch res {
                case .failure(let err):
                    AICallLog.write("\(self.tag) cascade stt(\(self.sttBackend.rawValue)) closed: \(err.localizedDescription)")
                    self.failSTTOnQueue("听写连接失败：\(err.localizedDescription)")
                case .success(let msg):
                    let txt: String?
                    switch msg {
                    case .string(let s): txt = s
                    case .data(let d): txt = String(decoding: d, as: UTF8.self)
                    @unknown default: txt = nil
                    }
                    if let txt { self.handleSTTMessage(txt) }
                    self.receiveSTT(gen: gen)
                }
            }
        }
    }

    private func handleSTTMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if sttBackend == .soniox {
            handleSonioxEvent(event)
            return
        }
        guard let type = event["type"] as? String else { return }
        if sttBackend == .deepgram {
            handleDeepgramEvent(type, event: event)
        } else {
            handleOpenAISTTEvent(type, event: event)
        }
    }

    private func handleDeepgramEvent(_ type: String, event: [String: Any]) {
        switch type {
        case "Results":
            let ch = event["channel"] as? [String: Any]
            let alts = ch?["alternatives"] as? [[String: Any]]
            let transcript = (alts?.first?["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isFinal = (event["is_final"] as? Bool) == true
            let speechFinal = (event["speech_final"] as? Bool) == true

            if !transcript.isEmpty {
                if !dgInterimActive {
                    dgInterimActive = true
                    onSpeechStarted?()
                }
                if isFinal {
                    dgFinalBuffer = Self.joinSegments(dgFinalBuffer, transcript)
                    onHeardDelta?(transcript)
                }
            }
            if speechFinal {
                commitDeepgramUtterance()
            }
        case "UtteranceEnd":
            commitDeepgramUtterance()
        default:
            break
        }
    }

    private func commitDeepgramUtterance() {
        let wasSpeaking = dgInterimActive
        let phrase = dgFinalBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        dgFinalBuffer = ""
        dgInterimActive = false
        if longHoldActive {
            if !phrase.isEmpty {
                longHoldBuffer = Self.joinSegments(longHoldBuffer, phrase)
            }
            return
        }
        if wasSpeaking { onSpeechStopped?() }
        guard !phrase.isEmpty else { return }
        onHeard?(phrase)
        enqueueUtterance(phrase, longCleanup: false)
    }

    private func handleOpenAISTTEvent(_ type: String, event: [String: Any]) {
        if !type.hasSuffix(".delta") {
            AICallLog.write("\(tag) cascade-stt \(type == "error" ? "error \(event)" : type)")
        }
        switch type {
        case "transcription_session.created", "session.created":
            sendOpenAISTTConfig()
        case "transcription_session.updated", "session.updated":
            sttReady = true
            AICallLog.write("\(tag) cascade: OpenAI STT ready")
        case "input_audio_buffer.speech_started":
            oaiHeardDelta = ""
            onSpeechStarted?()
        case "input_audio_buffer.speech_stopped":
            onSpeechStopped?()
        case "conversation.item.input_audio_transcription.delta":
            if let d = event["delta"] as? String, !d.isEmpty {
                oaiHeardDelta += d
                onHeardDelta?(d)
            }
        case "conversation.item.input_audio_transcription.completed":
            let t = ((event["transcript"] as? String) ?? oaiHeardDelta)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            oaiHeardDelta = ""
            guard !t.isEmpty else { return }
            if longHoldActive {
                longHoldBuffer = Self.joinSegments(longHoldBuffer, t)
                return
            }
            onHeard?(t)
            enqueueUtterance(t, longCleanup: false)
        case "error":
            let err = event["error"] as? [String: Any]
            let msg = (err?["message"] as? String) ?? "听写出错"
            if !sttReady { onError?("听写启动失败：\(msg)") }
        default:
            break
        }
    }

    // MARK: - Stage 2 (Intent Cleanup + Streaming MT) + Stage 3 (Streaming Lifelike TTS)

    private func enqueueUtterance(_ text: String, longCleanup: Bool) {
        pipelineLock.lock()
        guard !_pipelineClosed else {
            pipelineLock.unlock()
            return
        }
        utteranceQueue.append((text: text, longCleanup: longCleanup))
        let shouldStart = !pipelineRunning
        if shouldStart { pipelineRunning = true }
        pipelineLock.unlock()
        guard shouldStart else { return }
        let task = Task<Void, Never> { [weak self] in
            await self?.drainUtterances()
        }
        pipelineLock.lock()
        if _pipelineClosed {
            pipelineLock.unlock()
            task.cancel()
        } else {
            activeTask = task
            pipelineLock.unlock()
        }
    }

    private func registerTTSTask(_ task: Task<Void, Never>, id: UUID) {
        pipelineLock.lock()
        if _pipelineClosed {
            pipelineLock.unlock()
            task.cancel()
            return
        }
        activeTTSTasks[id] = task
        pipelineLock.unlock()
    }

    private func registerHTTPHandle(_ handle: ChunkedHTTPStreamHandle, id: UUID) {
        pipelineLock.lock()
        if _pipelineClosed {
            pipelineLock.unlock()
            handle.cancel()
            return
        }
        activeHTTPHandles[id] = handle
        pipelineLock.unlock()
    }

    private func unregisterTTSTask(_ taskID: UUID, handleID: UUID) {
        pipelineLock.lock()
        activeTTSTasks.removeValue(forKey: taskID)
        activeHTTPHandles.removeValue(forKey: handleID)
        pipelineLock.unlock()
    }

    private func popNextUtterance() -> (text: String, longCleanup: Bool)? {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        if _pipelineClosed || utteranceQueue.isEmpty {
            pipelineRunning = false
            return nil
        }
        return utteranceQueue.removeFirst()
    }

    private func drainUtterances() async {
        while !Task.isCancelled && !isClosed {
            guard let item = popNextUtterance() else { return }
            await translateAndSpeak(item.text, longCleanup: item.longCleanup)
        }
    }

    private final class FirstAudioTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var logged = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if logged { return false }
            logged = true
            return true
        }
    }

    private struct PrefetchedTTS {
        let stream: AsyncThrowingStream<HTTPChunkEvent, Error>
        let handle: ChunkedHTTPStreamHandle
        let provider: String
        let fishModel: String?
    }

    private func translateAndSpeak(_ sourceText: String, longCleanup: Bool) async {
        guard !Task.isCancelled, !isClosed else { return }
        let (cfg, contextPairs, crossContext) = queue.sync {
            (self.config, self.recentPairs, self.otherPartyContext)
        }
        let t0 = Date()

        let ownerHint = cfg.ownerName.trimmingCharacters(in: .whitespaces).isEmpty
            ? ""
            : " Your client's name is \(cfg.ownerName); never misspell it."
        let glossaryClean = cfg.glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        let glossaryHint = glossaryClean.isEmpty
            ? ""
            : "\nImportant call vocabulary / names / accent hints: \(glossaryClean)."
        let crossBlock = crossContext.isEmpty
            ? ""
            : "\nRecent context from the other side of the call (use this to resolve accents, homophones, and pronouns — do NOT translate these notes):\n"
                + crossContext.joined(separator: "\n")
        let isToChinese = cfg.targetLangCode == "zh"
        let accentRule = isToChinese
            ? "- The caller is on a phone line and may have a strong regional or non-native accent, slang, idioms, or slight ASR typos. Translate the TRUE intended meaning and slang sense into natural spoken Simplified Chinese (never literal word-for-word). If a critical number/name/word is clearly garbled and impossible to tell, translate the clear part and briefly note \"（刚才有个词没太听清）\" instead of inventing a wrong meaning."
            : "- The transcript comes from casual spoken Mandarin (possibly accented or containing minor ASR homophone typos like mixed z/zh, c/ch, s/sh, n/l, f/h, in/ing). First mentally organize what the speaker REALLY means (like smart voice-dictation cleanup: resolve fillers, hesitations, repetitions, self-corrections, and phonetic slips using context), then express that clear intent in smooth, idiomatic, natural spoken \(cfg.targetLangName)."
        let longCleanupNote = longCleanup
            ? "\n- LONG EXPLANATION MODE: The speaker just spoke a longer multi-part thought across pauses. Organize all their points cleanly into ONE coherent, well-paced, natural spoken \(cfg.targetLangName) message — drop all false starts and repetitions, and keep EVERY number, price, quantity, date, and condition 100% exact."
            : ""
        let systemPrompt = """
        You are a warm, natural, native-level phone interpreter translating \(cfg.sourceLangName) into spoken \(cfg.targetLangName).\(ownerHint)\(glossaryHint)\(crossBlock)
        Rules:
        \(accentRule)\(longCleanupNote)
        - Sound like a real person talking casually and politely on a phone call — NEVER translate stiffly word-for-word.
        - Drop filler words ("这个", "那个", "嗯") and self-corrections; convey the real intent smoothly.
        - Keep every number, price, date, time, address, and person/company name 100% exact.
        - Output ONLY the spoken \(cfg.targetLangName) translation. Never add meta-commentary like "Okay, let me translate that", quotes, or prefixes.
        """

        var messages: [[String: String]] = [["role": "system", "content": systemPrompt]]
        for pair in contextPairs.suffix(4) {
            messages.append(["role": "user", "content": pair.src])
            messages.append(["role": "assistant", "content": pair.dst])
        }
        messages.append(["role": "user", "content": sourceText])

        let mtBase = cfg.mtBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? cfg.openAIBase : cfg.mtBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let mtKey = cfg.mtKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? cfg.openAIKey : cfg.mtKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let mtModel = cfg.mtModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gpt-5.4-nano" : cfg.mtModel.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanBase = mtBase.hasSuffix("/v1") ? String(mtBase.dropLast(3)) : mtBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(cleanBase)/v1/chat/completions") else {
            if !Task.isCancelled && !isClosed { onTurnSkipped?() }
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(mtKey)", forHTTPHeaderField: "Authorization")
        var mtPayload: [String: Any] = [
            "model": mtModel,
            "stream": true,
            "messages": messages,
        ]
        let lowerMTModel = mtModel.lowercased()
        if lowerMTModel.hasPrefix("gpt-5") || lowerMTModel.hasPrefix("o1") || lowerMTModel.hasPrefix("o3") || lowerMTModel.hasPrefix("o4") {
            mtPayload["reasoning_effort"] = "none"
            mtPayload["max_completion_tokens"] = longCleanup ? 512 : 256
        } else {
            mtPayload["max_tokens"] = longCleanup ? 512 : 256
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: mtPayload)

        var fullTranslation = ""
        var clauseBuf = ""
        var firstTokenLogged = false
        let firstAudio = FirstAudioTracker()

        // Prefetch each clause's TTS HTTP stream concurrently as soon as MT finishes
        // the clause, while playing audio strictly in FIFO clause order.
        var ttsChain: Task<Void, Never>? = nil
        func queueClauseForTTS(_ clause: String) {
            guard !Task.isCancelled, !self.isClosed else { return }
            let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }

            let taskID = UUID()
            let handleID = UUID()
            var prefetched: PrefetchedTTS?
            if let spec = self.buildPrimaryTTSRequest(trimmed, cfg: cfg) {
                let opened = ChunkedHTTPClient.shared.stream(request: spec.request)
                self.registerHTTPHandle(opened.handle, id: handleID)
                prefetched = PrefetchedTTS(
                    stream: opened.stream,
                    handle: opened.handle,
                    provider: spec.provider,
                    fishModel: spec.fishModel
                )
            }
            let prev = ttsChain
            let nextTask = Task { [weak self] in
                defer {
                    prefetched?.handle.cancel()
                    self?.unregisterTTSTask(taskID, handleID: handleID)
                }
                await prev?.value
                guard !Task.isCancelled, let self, !self.isClosed else { return }
                await self.streamTTS(
                    trimmed,
                    cfg: cfg,
                    startedAt: t0,
                    prefetched: prefetched,
                    firstAudio: firstAudio
                )
            }
            self.registerTTSTask(nextTask, id: taskID)
            ttsChain = nextTask
        }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                AICallLog.write("\(tag) cascade MT HTTP \(code)")
                if !Task.isCancelled && !isClosed { onTurnSkipped?() }
                return
            }
            for try await line in bytes.lines {
                if Task.isCancelled || isClosed { break }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let delta = choices.first?["delta"] as? [String: Any],
                      let token = delta["content"] as? String, !token.isEmpty else { continue }

                if !firstTokenLogged {
                    firstTokenLogged = true
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    AICallLog.write("\(tag) cascade MT first token +\(ms) ms (\(mtModel))")
                }
                fullTranslation += token
                clauseBuf += token
                onSaidDelta?(token)

                if Self.shouldFlushClause(clauseBuf) {
                    queueClauseForTTS(clauseBuf)
                    clauseBuf = ""
                }
            }
        } catch {
            if !Task.isCancelled && !isClosed {
                AICallLog.write("\(tag) cascade MT error: \(error.localizedDescription)")
            }
        }

        guard !Task.isCancelled, !isClosed else {
            ttsChain?.cancel()
            return
        }

        if !clauseBuf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queueClauseForTTS(clauseBuf)
        }

        let finalText = fullTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !finalText.isEmpty {
            onSaid?(finalText)
            queue.async { [weak self] in
                guard let self, !self.closed else { return }
                self.recentPairs.append((src: sourceText, dst: finalText))
                if self.recentPairs.count > 6 { self.recentPairs.removeFirst() }
            }
        } else {
            // MT produced no output (network error / empty response): pop the pending
            // FIFO caption turn so subsequent translations stay aligned.
            onTurnSkipped?()
        }
        await ttsChain?.value
    }

    static func shouldFlushClause(_ buf: String) -> Bool {
        let trimmed = buf.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        if ".?!。？！;；\n".contains(last), trimmed.count >= 2 { return true }
        if ",，".contains(last), trimmed.count >= 14 { return true }
        return false
    }

    // MARK: - Stage 3: Streaming Lifelike TTS (24 kHz PCM16, Chunked + Prefetched)

    private enum TTSStreamOutcome {
        case ok
        case httpError(code: Int, message: String)
        case transportError(String)
    }

    private func buildPrimaryTTSRequest(_ text: String, cfg: Config) -> (request: URLRequest, provider: String, fishModel: String?)? {
        switch cfg.ttsProvider {
        case "fish" where !cfg.fishKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            let (disabled, overrideModel) = currentFishFallbackState()
            if disabled {
                return buildOpenAITTSRequest(text, cfg: cfg).map { ($0, "openai-tts", nil) }
            }
            let configuredModel = cfg.fishModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "s2.1-pro" : cfg.fishModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeModel = overrideModel ?? configuredModel
            return buildFishTTSRequest(text, cfg: cfg, model: activeModel).map { ($0, "fish-audio(\(activeModel))", activeModel) }
        case "cartesia" where !cfg.cartesiaKey.isEmpty:
            return buildCartesiaTTSRequest(text, cfg: cfg).map { ($0, "cartesia", nil) }
        case "elevenlabs" where !cfg.elevenLabsKey.isEmpty:
            return buildElevenLabsTTSRequest(text, cfg: cfg).map { ($0, "elevenlabs", nil) }
        default:
            return buildOpenAITTSRequest(text, cfg: cfg).map { ($0, "openai-tts", nil) }
        }
    }

    private func buildFishTTSRequest(_ text: String, cfg: Config, model: String) -> URLRequest? {
        guard let url = URL(string: "https://api.fish.audio/v1/tts") else { return nil }
        let cleanKey = cfg.fishKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = FishAudioService.buildTTSPayload(
            text: text,
            voiceID: cfg.fishVoiceID,
            speed: cfg.fishSpeechSpeed
        )
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(model, forHTTPHeaderField: "model")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func buildCartesiaTTSRequest(_ text: String, cfg: Config) -> URLRequest? {
        guard let url = URL(string: "https://api.cartesia.ai/tts/bytes") else { return nil }
        let voiceID = cfg.cartesiaVoiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "a0e99841-438c-4a64-b679-ae501e7d6091"
            : cfg.cartesiaVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(cfg.cartesiaKey, forHTTPHeaderField: "X-API-Key")
        req.setValue("2025-04-16", forHTTPHeaderField: "Cartesia-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model_id": "sonic-2",
            "transcript": text,
            "voice": ["mode": "id", "id": voiceID],
            "language": cfg.targetLangCode,
            "output_format": [
                "container": "raw",
                "encoding": "pcm_s16le",
                "sample_rate": 24_000,
            ] as [String: Any],
        ])
        return req
    }

    private func buildElevenLabsTTSRequest(_ text: String, cfg: Config) -> URLRequest? {
        let voiceID = cfg.elevenLabsVoiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "21m00Tcm4TlvDq8ikWAM"
            : cfg.elevenLabsVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)/stream?output_format=pcm_24000&optimize_streaming_latency=4") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue(cfg.elevenLabsKey, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "model_id": "eleven_flash_v2_5",
        ])
        return req
    }

    private func buildOpenAITTSRequest(_ text: String, cfg: Config) -> URLRequest? {
        guard let url = URL(string: cfg.openAIBase + "/v1/audio/speech") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(cfg.openAIKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": "gpt-4o-mini-tts",
            "voice": cfg.openAIVoice,
            "input": text,
            "response_format": "pcm",
            "instructions": "Speak naturally, warmly, and casually like a real person on a live phone call. Relaxed conversational pace, natural intonation, never robotic.",
        ])
        return req
    }

    private func streamTTS(
        _ text: String,
        cfg: Config,
        startedAt: Date,
        prefetched: PrefetchedTTS?,
        firstAudio: FirstAudioTracker
    ) async {
        guard !Task.isCancelled, !isClosed else { return }
        switch cfg.ttsProvider {
        case "fish" where !cfg.fishKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            await streamFishAudioTTS(text, cfg: cfg, startedAt: startedAt, prefetched: prefetched, firstAudio: firstAudio)
        case "cartesia" where !cfg.cartesiaKey.isEmpty:
            await streamCartesiaTTS(text, cfg: cfg, startedAt: startedAt, prefetched: prefetched, firstAudio: firstAudio)
        case "elevenlabs" where !cfg.elevenLabsKey.isEmpty:
            await streamElevenLabsTTS(text, cfg: cfg, startedAt: startedAt, prefetched: prefetched, firstAudio: firstAudio)
        default:
            if let pre = prefetched, pre.provider == "openai-tts" {
                _ = await consumePCM24kStream(pre.stream, handle: pre.handle, provider: pre.provider, startedAt: startedAt, firstAudio: firstAudio)
            } else {
                _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
            }
        }
    }

    private func streamFishAudioTTS(
        _ text: String,
        cfg: Config,
        startedAt: Date,
        prefetched: PrefetchedTTS?,
        firstAudio: FirstAudioTracker
    ) async {
        let hasOpenAIFallback = !cfg.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let (disabled, overrideModel) = currentFishFallbackState()
        if disabled {
            if hasOpenAIFallback {
                if let pre = prefetched, pre.provider == "openai-tts" {
                    _ = await consumePCM24kStream(pre.stream, handle: pre.handle, provider: pre.provider, startedAt: startedAt, firstAudio: firstAudio)
                } else {
                    _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
                }
            }
            return
        }

        let configuredModel = cfg.fishModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "s2.1-pro" : cfg.fishModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeModel = overrideModel ?? configuredModel

        let firstResult: TTSStreamOutcome
        if let pre = prefetched, pre.fishModel == activeModel {
            firstResult = await consumePCM24kStream(pre.stream, handle: pre.handle, provider: pre.provider, startedAt: startedAt, firstAudio: firstAudio)
        } else {
            prefetched?.handle.cancel()
            firstResult = await runFishAudioRequest(
                text: text,
                cfg: cfg,
                model: activeModel,
                startedAt: startedAt,
                firstAudio: firstAudio
            )
        }
        guard !Task.isCancelled, !isClosed else { return }
        switch firstResult {
        case .ok:
            return
        case .httpError(let code, let msg):
            // Fish Audio HTTP 402 ("Insufficient API credit"): automatically switch this call to
            // `s2.1-pro-free` so the customer STILL hears the user's real cloned voice immediately!
            if FishAudioService.isInsufficientCredit(statusCode: code, message: msg),
               activeModel != FishAudioService.freeFallbackModel {
                setFishModelOverride(FishAudioService.freeFallbackModel)
                emitWarningOnce(
                    key: "fish-402-free",
                    message: "Fish Audio（\(activeModel)）余额不足，本通电话已自动切到免费版 \(FishAudioService.freeFallbackModel) 继续用你的音色发声（如需正式版请到 fish.audio 充值按量余额）"
                )
                let retry = await runFishAudioRequest(
                    text: text,
                    cfg: cfg,
                    model: FishAudioService.freeFallbackModel,
                    startedAt: startedAt,
                    firstAudio: firstAudio
                )
                if case .ok = retry { return }
            }
            if code == 401 || code == 403 {
                disableFishForCall()
            }
            let detail = msg.isEmpty ? "HTTP \(code)" : "HTTP \(code)：\(msg)"
            if hasOpenAIFallback {
                emitWarningOnce(
                    key: "fish-fallback-openai",
                    message: "Fish Audio 克隆发声失败（\(detail)），已自动用 OpenAI 真人声兜底，确保客户听得见"
                )
                _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
            } else {
                emitWarningOnce(
                    key: "fish-failed-no-fallback",
                    message: "Fish Audio 发声失败（\(detail)），客户可能听不到声音"
                )
            }
        case .transportError(let desc):
            if hasOpenAIFallback {
                emitWarningOnce(
                    key: "fish-transport-openai",
                    message: "Fish Audio 网络连接波动（\(desc)），本句已自动用 OpenAI 真人声兜底"
                )
                _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
            }
        }
    }

    private func runFishAudioRequest(
        text: String,
        cfg: Config,
        model: String,
        startedAt: Date,
        firstAudio: FirstAudioTracker
    ) async -> TTSStreamOutcome {
        guard let req = buildFishTTSRequest(text, cfg: cfg, model: model) else {
            return .transportError("地址无效")
        }
        return await streamRawPCM24k(
            request: req,
            provider: "fish-audio(\(model))",
            startedAt: startedAt,
            firstAudio: firstAudio
        )
    }

    private func streamCartesiaTTS(
        _ text: String,
        cfg: Config,
        startedAt: Date,
        prefetched: PrefetchedTTS?,
        firstAudio: FirstAudioTracker
    ) async {
        let outcome: TTSStreamOutcome
        if let pre = prefetched, pre.provider == "cartesia" {
            outcome = await consumePCM24kStream(pre.stream, handle: pre.handle, provider: "cartesia", startedAt: startedAt, firstAudio: firstAudio)
        } else if let req = buildCartesiaTTSRequest(text, cfg: cfg) {
            outcome = await streamRawPCM24k(request: req, provider: "cartesia", startedAt: startedAt, firstAudio: firstAudio)
        } else {
            return
        }
        if case .ok = outcome { return }
        guard !Task.isCancelled, !isClosed else { return }
        if !cfg.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emitWarningOnce(key: "cartesia-fallback", message: "Cartesia 发声异常，已自动切 OpenAI 真人声兜底")
            _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
        }
    }

    private func streamElevenLabsTTS(
        _ text: String,
        cfg: Config,
        startedAt: Date,
        prefetched: PrefetchedTTS?,
        firstAudio: FirstAudioTracker
    ) async {
        let outcome: TTSStreamOutcome
        if let pre = prefetched, pre.provider == "elevenlabs" {
            outcome = await consumePCM24kStream(pre.stream, handle: pre.handle, provider: "elevenlabs", startedAt: startedAt, firstAudio: firstAudio)
        } else if let req = buildElevenLabsTTSRequest(text, cfg: cfg) {
            outcome = await streamRawPCM24k(request: req, provider: "elevenlabs", startedAt: startedAt, firstAudio: firstAudio)
        } else {
            return
        }
        if case .ok = outcome { return }
        guard !Task.isCancelled, !isClosed else { return }
        if !cfg.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emitWarningOnce(key: "elevenlabs-fallback", message: "ElevenLabs 发声异常，已自动切 OpenAI 真人声兜底")
            _ = await streamOpenAITTS(text, cfg: cfg, startedAt: startedAt, firstAudio: firstAudio)
        }
    }

    @discardableResult
    private func streamOpenAITTS(
        _ text: String,
        cfg: Config,
        startedAt: Date,
        firstAudio: FirstAudioTracker
    ) async -> TTSStreamOutcome {
        guard let req = buildOpenAITTSRequest(text, cfg: cfg) else {
            return .transportError("OpenAI 地址无效")
        }
        return await streamRawPCM24k(request: req, provider: "openai-tts", startedAt: startedAt, firstAudio: firstAudio)
    }

    private func unregisterHTTPHandle(_ handleID: UUID) {
        pipelineLock.lock()
        activeHTTPHandles.removeValue(forKey: handleID)
        pipelineLock.unlock()
    }

    private func streamRawPCM24k(
        request: URLRequest,
        provider: String,
        startedAt: Date,
        firstAudio: FirstAudioTracker
    ) async -> TTSStreamOutcome {
        guard !Task.isCancelled, !isClosed else { return .ok }
        let handleID = UUID()
        let opened = ChunkedHTTPClient.shared.stream(request: request)
        registerHTTPHandle(opened.handle, id: handleID)
        defer {
            opened.handle.cancel()
            unregisterHTTPHandle(handleID)
        }
        return await consumePCM24kStream(
            opened.stream,
            handle: opened.handle,
            provider: provider,
            startedAt: startedAt,
            firstAudio: firstAudio
        )
    }

    private func consumePCM24kStream(
        _ stream: AsyncThrowingStream<HTTPChunkEvent, Error>,
        handle: ChunkedHTTPStreamHandle,
        provider: String,
        startedAt: Date,
        firstAudio: FirstAudioTracker
    ) async -> TTSStreamOutcome {
        var statusCode = 0
        var errData = Data()
        var buf = Data()
        buf.reserveCapacity(8_192)
        var sentAny = false

        do {
            for try await event in stream {
                if Task.isCancelled || isClosed {
                    handle.cancel()
                    return .ok
                }
                switch event {
                case .response(let code):
                    statusCode = code
                case .data(let chunk):
                    guard !chunk.isEmpty else { continue }
                    if statusCode != 200 {
                        if errData.count < 512 {
                            let take = min(512 - errData.count, chunk.count)
                            errData.append(chunk.prefix(take))
                        }
                        if errData.count >= 512 {
                            handle.cancel()
                            let msg = FishAudioService.extractErrorMessage(errData) ?? ""
                            AICallLog.write("\(tag) cascade TTS(\(provider)) HTTP \(statusCode)\(msg.isEmpty ? "" : ": \(msg)")")
                            return .httpError(code: statusCode, message: msg)
                        }
                        continue
                    }
                    // Emit first chunk at 40 ms (1920 bytes @ 24 kHz mono PCM16) for fast speech onset,
                    // then 80 ms chunks (3840 bytes) using chunked network buffers (zero per-byte hops).
                    buf.append(chunk)
                    while true {
                        let threshold = sentAny ? 3_840 : 1_920
                        guard buf.count >= threshold else { break }
                        let emitCount = buf.count & ~1
                        let out = Data(buf.prefix(emitCount))
                        buf.removeFirst(emitCount)
                        if Task.isCancelled || isClosed {
                            handle.cancel()
                            return .ok
                        }
                        if firstAudio.claim() {
                            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
                            AICallLog.write("\(tag) cascade TTS(\(provider)) first audio +\(ms) ms")
                        }
                        sentAny = true
                        onAudio?(out)
                    }
                }
            }
            if Task.isCancelled || isClosed { return .ok }
            if statusCode != 200 {
                let msg = FishAudioService.extractErrorMessage(errData) ?? ""
                AICallLog.write("\(tag) cascade TTS(\(provider)) HTTP \(statusCode)\(msg.isEmpty ? "" : ": \(msg)")")
                return .httpError(code: statusCode, message: msg)
            }
            if buf.count >= 2 {
                let emitCount = buf.count & ~1
                let out = Data(buf.prefix(emitCount))
                if firstAudio.claim() {
                    let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
                    AICallLog.write("\(tag) cascade TTS(\(provider)) first audio +\(ms) ms")
                }
                sentAny = true
                onAudio?(out)
            }
            return sentAny ? .ok : .transportError("返回空音频")
        } catch {
            if Task.isCancelled || isClosed { return .ok }
            AICallLog.write("\(tag) cascade TTS(\(provider)) error: \(error.localizedDescription)")
            return .transportError(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private static func joinSegments(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        // Add space between Latin/ASCII segments; keep CJK segments compact.
        if let last = left.unicodeScalars.last, let first = right.unicodeScalars.first,
           last.isASCII && first.isASCII {
            return left + " " + right
        }
        return left + right
    }

    private static func extractSpokenFromContextNote(_ note: String) -> String {
        if let range = note.range(of: ": ") {
            return String(note[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Shared Chunked HTTP Streaming Client (URLSessionDataDelegate)

enum HTTPChunkEvent: Sendable {
    case response(Int)
    case data(Data)
}

final class ChunkedHTTPStreamHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelAction: (() -> Void)?

    init(_ cancelAction: @escaping () -> Void) {
        self.cancelAction = cancelAction
    }

    func cancel() {
        let action: (() -> Void)? = {
            lock.lock()
            defer { lock.unlock() }
            let a = cancelAction
            cancelAction = nil
            return a
        }()
        action?()
    }
}

final class ChunkedHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ChunkedHTTPClient()

    private let lock = NSLock()
    private var continuations: [Int: AsyncThrowingStream<HTTPChunkEvent, Error>.Continuation] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 45
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    func stream(request: URLRequest) -> (stream: AsyncThrowingStream<HTTPChunkEvent, Error>, handle: ChunkedHTTPStreamHandle) {
        let task = session.dataTask(with: request)
        let taskID = task.taskIdentifier
        let stream = AsyncThrowingStream<HTTPChunkEvent, Error> { continuation in
            self.lock.lock()
            self.continuations[taskID] = continuation
            self.lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(taskID)
                task.cancel()
            }
            task.resume()
        }
        let handle = ChunkedHTTPStreamHandle { [weak self] in
            if let cont = self?.removeContinuation(taskID) {
                cont.finish()
            }
            task.cancel()
        }
        return (stream, handle)
    }

    @discardableResult
    private func removeContinuation(_ taskID: Int) -> AsyncThrowingStream<HTTPChunkEvent, Error>.Continuation? {
        lock.lock()
        defer { lock.unlock() }
        return continuations.removeValue(forKey: taskID)
    }

    private func continuation(for taskID: Int) -> AsyncThrowingStream<HTTPChunkEvent, Error>.Continuation? {
        lock.lock()
        defer { lock.unlock() }
        return continuations[taskID]
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        continuation(for: dataTask.taskIdentifier)?.yield(.response(code))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        continuation(for: dataTask.taskIdentifier)?.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let cont = removeContinuation(task.taskIdentifier) else { return }
        if let error {
            cont.finish(throwing: error)
        } else {
            cont.finish()
        }
    }
}
