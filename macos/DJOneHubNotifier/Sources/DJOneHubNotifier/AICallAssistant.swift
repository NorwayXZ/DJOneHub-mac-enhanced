import Foundation
import Security
import SwiftUI

// MARK: - Settings

/// Where the call AI lives and how it sounds.
@MainActor
final class AICallSettings: ObservableObject {
    static let shared = AICallSettings()

    @Published var apiKey: String { didSet { KeyFile.write(apiKey) } }
    @AppStorage("ai.baseURL") var baseURL = "https://api.openai.com"
    @AppStorage("ai.realtimeModel") var realtimeModel = "gpt-realtime-2.1"
    @AppStorage("ai.textModel") var textModel = "gpt-5.4-mini"
    @AppStorage("ai.voice") var voice = "cedar"
    @AppStorage("ai.ownerName") var ownerName = ""
    @AppStorage("ai.autoScreen") var autoScreenIncoming = false

    /// Translation engine choice (OpenAI provider):
    /// - "realtime_webrtc": ChatGPT flagship lifelike voice (`gpt-realtime-2.1`) over WebRTC UDP + fast 280 ms VAD + locked source language (default & recommended)
    /// - "cascade": Ultra-fast 3-stage pipeline (Deepgram/OpenAI STT -> gpt-5.4-nano/Groq MT -> Cartesia/ElevenLabs/OpenAI lifelike TTS)
    /// - "simultaneous_webrtc": OpenAI `gpt-realtime-translate` streaming model over WebRTC UDP
    @AppStorage("ai.translateEngine") var translateEngine = "realtime_webrtc"
    /// Use WebRTC UDP/Opus bridge (falls back to WebSocket automatically if UDP fails).
    @AppStorage("ai.useWebRTC") var useWebRTC = true

    // Fast Cascade optional extra keys (stored in 0600 private files under Application Support)
    /// "soniox" | "deepgram" | "openai"
    @AppStorage("ai.cascadeSTTProvider") var cascadeSTTProvider = "soniox"
    @Published var sonioxKey: String { didSet { KeyFile.write(sonioxKey, name: "ai-soniox.key") } }
    @AppStorage("ai.sonioxModel") var sonioxModel = "stt-rt-v6"
    @Published var deepgramKey: String { didSet { KeyFile.write(deepgramKey, name: "ai-deepgram.key") } }
    @AppStorage("ai.deepgramModel") var deepgramModel = "nova-3"
    @AppStorage("ai.cascadeMTBaseURL") var cascadeMTBaseURL = ""
    @Published var cascadeMTKey: String { didSet { KeyFile.write(cascadeMTKey, name: "ai-cascade-mt.key") } }
    @AppStorage("ai.cascadeMTModel") var cascadeMTModel = "gpt-5.4-nano"
    /// "openai" | "cartesia" | "elevenlabs"
    @AppStorage("ai.cascadeTTSProvider") var cascadeTTSProvider = "openai"
    @Published var cartesiaKey: String { didSet { KeyFile.write(cartesiaKey, name: "ai-cartesia.key") } }
    @AppStorage("ai.cartesiaVoiceID") var cartesiaVoiceID = ""
    @Published var elevenLabsKey: String { didSet { KeyFile.write(elevenLabsKey, name: "ai-elevenlabs.key") } }
    @AppStorage("ai.elevenLabsVoiceID") var elevenLabsVoiceID = ""

    // Fish Audio pay-as-you-go cross-lingual voice cloning (outbound only: your voice speaks English to caller!)
    @AppStorage("ai.fishVoiceCloneEnabled") var fishVoiceCloneEnabled = false
    @Published var fishKey: String { didSet { KeyFile.write(fishKey, name: "ai-fish.key") } }
    @AppStorage("ai.fishModel") var fishModel = "s2.1-pro"
    @AppStorage("ai.fishVoiceID") var fishVoiceID = ""
    @AppStorage("ai.fishVoiceTitle") var fishVoiceTitle = ""
    /// Speaking speed for Fish Audio cloned outbound speech (0.85..1.1; 0.95 recommended for telephone clarity).
    @AppStorage("ai.fishSpeechSpeed") var fishSpeechSpeed: Double = 0.95
    /// Applies real-time de-box / consonant-clarity EQ on cloned speech before 8 kHz phone decimation.
    @AppStorage("ai.fishTelephoneClarity") var fishTelephoneClarity = true

    /// Headset mode: disables the speaker echo-gate so you can speak naturally
    /// while hearing the Chinese translation, and switches noise reduction to `near_field`.
    @AppStorage("ai.headsetMode") var headsetMode = false
    /// Original caller voice volume underneath the Chinese translation (0.0 – 0.6).
    @AppStorage("ai.callerMonitorVolume") var callerMonitorVolume: Double = 0.18
    /// Automatically refresh the rolling business summary while on a call.
    @AppStorage("ai.autoLiveSummary") var autoLiveSummary = true
    /// Automatically summarize the customer's continuous monologue into a plain-Chinese
    /// takeaway card right when they stop speaking (just before you reply).
    @AppStorage("ai.autoCustomerTurnDigest") var autoCustomerTurnDigest = true
    /// Optional voice mode: mute fragmented live Chinese playback while the customer
    /// is speaking, then speak the organized Chinese summary aloud once they finish.
    @AppStorage("ai.customerDigestVoiceMode") var customerDigestVoiceMode = false
    /// Auto-detect caller language at the start of a call. Off by default so
    /// accented English doesn't unexpectedly flip mid-call.
    @AppStorage("ai.autoDetectLanguage") var autoDetectLanguage = false
    /// Automatically play a pre-synthesized short greeting ("Hello!" etc.) in your
    /// active outbound voice the instant the call connects — eliminating pickup dead air.
    @AppStorage("ai.autoPickupGreeting") var autoPickupGreeting = true
    /// Optional custom pickup greeting text; empty uses the smart default per language.
    @AppStorage("ai.pickupGreetingText") var pickupGreetingText = ""
    /// Custom call vocabulary, names, company/product terms, or accent hints
    /// injected into both ASR (`transcription.prompt` / Deepgram `keyterm`) and interpreter prompts.
    @AppStorage("ai.glossary") var glossary = ""
    /// Pause tolerance before the AI cuts a turn: "fast" (280 ms), "balanced" (400 ms, default), "accurate" (560 ms).
    @AppStorage("ai.vadPace") var vadPace = "balanced"

    var vadTimings: (prefixMs: Int, silenceMs: Int) {
        switch vadPace {
        case "fast": return (200, 280)
        case "accurate": return (300, 560)
        default: return (260, 400)
        }
    }

    /// "openai" or "gemini": which live voice engine the call AI uses.
    @Published var provider = UserDefaults.standard.string(forKey: "ai.provider") ?? "openai" {
        didSet { UserDefaults.standard.set(provider, forKey: "ai.provider") }
    }
    @Published var geminiKey: String { didSet { KeyFile.write(geminiKey, name: "ai-gemini.key") } }
    @AppStorage("ai.geminiModel") var geminiModel = "gemini-3.8-live"
    @AppStorage("ai.geminiTextModel") var geminiTextModel = "gemini-flash-latest"
    @AppStorage("ai.geminiVoice") var geminiVoice = "Kore"

    var usesGemini: Bool { provider == "gemini" }
    var usesSimultaneous: Bool { !usesGemini && translateEngine == "simultaneous_webrtc" }
    var usesCascade: Bool { !usesGemini && translateEngine == "cascade" }
    var isConfigured: Bool {
        let key = usesGemini ? geminiKey : apiKey
        return !key.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: Active Model Introspection & One-Click Activation

    var hasOpenAIKey: Bool { !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasSonioxKey: Bool { !sonioxKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasDeepgramKey: Bool { !deepgramKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasGeminiKey: Bool { !geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasCartesiaKey: Bool { !cartesiaKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasElevenLabsKey: Bool { !elevenLabsKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasFishKey: Bool { !fishKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasFishVoiceID: Bool { !fishVoiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// True when Fish Audio pay-as-you-go voice cloning is enabled and ready for outbound calls.
    var isFishVoiceCloneReady: Bool { !usesGemini && fishVoiceCloneEnabled && hasFishKey && hasFishVoiceID }

    func setFishVoiceCloneEnabled(_ enabled: Bool) {
        objectWillChange.send()
        fishVoiceCloneEnabled = enabled
        if enabled && usesGemini {
            provider = "openai"
        }
    }

    var effectiveCascadeSTT: String {
        switch cascadeSTTProvider {
        case "soniox" where hasSonioxKey: return "soniox"
        case "deepgram" where hasDeepgramKey: return "deepgram"
        case "openai": return "openai"
        default:
            if hasSonioxKey { return "soniox" }
            if hasDeepgramKey { return "deepgram" }
            return "openai"
        }
    }

    var effectiveCascadeTTS: String {
        switch cascadeTTSProvider {
        case "cartesia" where hasCartesiaKey: return "cartesia"
        case "elevenlabs" where hasElevenLabsKey: return "elevenlabs"
        default: return "openai"
        }
    }

    var isUsingSoniox: Bool { !usesGemini && translateEngine == "cascade" && cascadeSTTProvider == "soniox" }
    var isUsingDeepgram: Bool { !usesGemini && translateEngine == "cascade" && cascadeSTTProvider == "deepgram" }
    var isUsingOpenAIDirectRealtime: Bool { !usesGemini && translateEngine == "realtime_webrtc" }
    var isUsingOpenAISimultaneous: Bool { !usesGemini && translateEngine == "simultaneous_webrtc" }
    var isUsingOpenAICascadeOnly: Bool { !usesGemini && translateEngine == "cascade" && cascadeSTTProvider == "openai" }

    /// Full active pipeline description shown in Settings banner & pre-call panel.
    var activeModelBadgeText: String {
        if usesGemini {
            return "Gemini Live（\(geminiModel) · \(geminiVoice)）"
        }
        let cloneSuffix: String = {
            guard isFishVoiceCloneReady else { return "" }
            let name = fishVoiceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? " · 外语用我的声音(Fish)" : " · 外语用「\(name)」(Fish)"
        }()
        switch translateEngine {
        case "cascade":
            let stt: String
            switch effectiveCascadeSTT {
            case "soniox":
                let m = sonioxModel.trimmingCharacters(in: .whitespacesAndNewlines)
                stt = "Soniox \(m.isEmpty ? "stt-rt-v6" : m)"
            case "deepgram":
                let dm = deepgramModel.trimmingCharacters(in: .whitespacesAndNewlines)
                stt = "Deepgram \(dm.isEmpty ? "nova-3" : dm)"
            default:
                stt = "OpenAI 听写"
            }
            let mt = cascadeMTModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "gpt-5.4-nano" : cascadeMTModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if isFishVoiceCloneReady {
                return "\(stt) → \(mt) → 我的音色(Fish) / 听中文(\(voice))"
            }
            let tts: String
            switch effectiveCascadeTTS {
            case "cartesia": tts = "Cartesia Sonic"
            case "elevenlabs": tts = "ElevenLabs Flash"
            default: tts = "OpenAI 真人声(\(voice))"
            }
            return "\(stt) → \(mt) → \(tts)"
        case "simultaneous_webrtc":
            return "OpenAI 同传（gpt-realtime-translate · \(useWebRTC ? "WebRTC" : "WS")）\(cloneSuffix)"
        default:
            return "ChatGPT 真人声（\(realtimeModel) · \(useWebRTC ? "WebRTC" : "WS") · \(voice)）\(cloneSuffix)"
        }
    }

    /// Concise model name shown in compact pills (e.g. DialPad).
    var activeModelShortName: String {
        if usesGemini { return "Gemini Live" }
        let cloneTag = isFishVoiceCloneReady ? " · 我的音色" : ""
        switch translateEngine {
        case "cascade":
            switch effectiveCascadeSTT {
            case "soniox": return "Soniox + ChatGPT\(cloneTag)"
            case "deepgram": return "Deepgram + ChatGPT\(cloneTag)"
            default: return "OpenAI 三段接力\(cloneTag)"
            }
        case "simultaneous_webrtc": return "OpenAI 同传\(cloneTag)"
        default: return "ChatGPT 真人声\(cloneTag)"
        }
    }

    /// Actionable warning when the selected model lacks a required API key.
    var activeMissingKeyWarning: String? {
        if usesGemini {
            return hasGeminiKey ? nil : "当前已启用 Gemini Live，请先在下方「Gemini Live」板块填入 Gemini Key"
        }
        if !hasOpenAIKey {
            return "请先在下方「OpenAI（ChatGPT）」板块填入 API Key"
        }
        if translateEngine == "cascade" && cascadeSTTProvider == "soniox" && !hasSonioxKey {
            return "已选中 Soniox，但还没填 Soniox Key（通话时会临时退回 OpenAI 听写）"
        }
        if translateEngine == "cascade" && cascadeSTTProvider == "deepgram" && !hasDeepgramKey {
            return "已选中 Deepgram，但还没填 Deepgram Key（通话时会临时退回 OpenAI 听写）"
        }
        if fishVoiceCloneEnabled && !hasFishKey {
            return "已开启「我的音色克隆」，请先在下方「Fish Audio 我的音色」板块填入 Fish API Key"
        }
        if fishVoiceCloneEnabled && !hasFishVoiceID {
            return "已开启「我的音色克隆」，请先在下方录 10 秒声音克隆或选择一个音色 ID"
        }
        return nil
    }

    func activateSoniox() {
        objectWillChange.send()
        provider = "openai"
        translateEngine = "cascade"
        cascadeSTTProvider = "soniox"
    }

    func activateDeepgram() {
        objectWillChange.send()
        provider = "openai"
        translateEngine = "cascade"
        cascadeSTTProvider = "deepgram"
    }

    func activateOpenAIRealtime() {
        objectWillChange.send()
        provider = "openai"
        translateEngine = "realtime_webrtc"
    }

    func activateOpenAISimultaneous() {
        objectWillChange.send()
        provider = "openai"
        translateEngine = "simultaneous_webrtc"
    }

    func activateGemini() {
        objectWillChange.send()
        provider = "gemini"
    }

    private init() {
        geminiKey = KeyFile.read("ai-gemini.key") ?? ""
        sonioxKey = KeyFile.read("ai-soniox.key") ?? ""
        deepgramKey = KeyFile.read("ai-deepgram.key") ?? ""
        cascadeMTKey = KeyFile.read("ai-cascade-mt.key") ?? ""
        cartesiaKey = KeyFile.read("ai-cartesia.key") ?? ""
        elevenLabsKey = KeyFile.read("ai-elevenlabs.key") ?? ""
        fishKey = KeyFile.read("ai-fish.key") ?? ""
        if let saved = KeyFile.read() {
            apiKey = saved
        } else if let old = Keychain.get("openai-api-key"), !old.isEmpty {
            apiKey = old
            KeyFile.write(old)
            Keychain.set("", for: "openai-api-key")
        } else {
            apiKey = ""
        }
    }

    var trimmedBase: String {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
        base = base.replacingOccurrences(of: "platform.openai.com", with: "api.openai.com")
        return base.isEmpty ? "https://api.openai.com" : base
    }
}

// MARK: - Live Model Catalog Fetcher (OpenAI, Soniox, Deepgram, Gemini, Custom MT)

/// Fetches and caches live model lists from each configured AI provider so the
/// user can freely discover and pick models instead of typing IDs from memory.
@MainActor
final class AIModelCatalog: ObservableObject {
    static let shared = AIModelCatalog()

    @Published var openAIRealtimeModels: [String] = []
    @Published var openAITextModels: [String] = []
    @Published var openAIAllModels: [String] = []
    @Published var openAILoading = false
    @Published var openAIStatus: String?

    @Published var sonioxRealtimeModels: [String] = []
    @Published var sonioxAllModels: [String] = []
    @Published var sonioxLoading = false
    @Published var sonioxStatus: String?

    @Published var deepgramModels: [String] = []
    @Published var deepgramLoading = false
    @Published var deepgramStatus: String?

    @Published var geminiLiveModels: [String] = []
    @Published var geminiTextModels: [String] = []
    @Published var geminiAllModels: [String] = []
    @Published var geminiLoading = false
    @Published var geminiStatus: String?

    @Published var customMTModels: [String] = []
    @Published var customMTLoading = false
    @Published var customMTStatus: String?

    @Published var fishVoices: [FishVoiceItem] = []
    @Published var fishLoading = false
    @Published var fishStatus: String?

    private enum CacheKey {
        static let openAIAll = "ai.cache.models.openai.all"
        static let sonioxRT = "ai.cache.models.soniox.rt"
        static let sonioxAll = "ai.cache.models.soniox.all"
        static let deepgram = "ai.cache.models.deepgram"
        static let geminiLive = "ai.cache.models.gemini.live"
        static let geminiText = "ai.cache.models.gemini.text"
        static let geminiAll = "ai.cache.models.gemini.all"
        static let customMT = "ai.cache.models.customMT"
        static let fishVoices = "ai.cache.models.fishVoices"
    }

    private init() {
        let d = UserDefaults.standard
        if let cached = d.stringArray(forKey: CacheKey.openAIAll), !cached.isEmpty {
            applyOpenAI(cached)
        }
        sonioxRealtimeModels = d.stringArray(forKey: CacheKey.sonioxRT) ?? []
        sonioxAllModels = d.stringArray(forKey: CacheKey.sonioxAll) ?? []
        deepgramModels = d.stringArray(forKey: CacheKey.deepgram) ?? []
        geminiLiveModels = d.stringArray(forKey: CacheKey.geminiLive) ?? []
        geminiTextModels = d.stringArray(forKey: CacheKey.geminiText) ?? []
        geminiAllModels = d.stringArray(forKey: CacheKey.geminiAll) ?? []
        customMTModels = d.stringArray(forKey: CacheKey.customMT) ?? []
        if let raw = d.data(forKey: CacheKey.fishVoices),
           let decoded = try? JSONDecoder().decode([FishVoiceItem].self, from: raw) {
            fishVoices = decoded
        }
    }

    private func applyOpenAI(_ all: [String]) {
        let split = Self.categorizeOpenAIModels(all)
        openAIAllModels = all
        openAIRealtimeModels = split.realtime
        openAITextModels = split.text
    }

    // MARK: Pure Parsers (unit-tested in --self-test)

    nonisolated static func parseOpenAICompatibleModels(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let list = (json["data"] as? [[String: Any]]) ?? (json["models"] as? [[String: Any]]) ?? []
        var seen = Set<String>()
        var ids: [String] = []
        for item in list {
            let raw = (item["id"] as? String) ?? (item["name"] as? String) ?? ""
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty && seen.insert(id).inserted { ids.append(id) }
        }
        return ids.sorted()
    }

    nonisolated static func categorizeOpenAIModels(_ all: [String]) -> (realtime: [String], text: [String]) {
        let realtime = all.filter { id in
            let l = id.lowercased()
            return (l.contains("realtime") || l.contains("live"))
                && !l.contains("transcribe") && !l.contains("whisper")
        }.sorted { a, b in
            // Prefer latest non-dated aliases first (e.g. gpt-realtime-2.1 before dated snapshots)
            let aDated = a.range(of: #"20\d{2}-\d{2}-\d{2}"#, options: .regularExpression) != nil
            let bDated = b.range(of: #"20\d{2}-\d{2}-\d{2}"#, options: .regularExpression) != nil
            if aDated != bDated { return !aDated }
            return a.localizedStandardCompare(b) == .orderedDescending
        }

        let excludedTokens = [
            "realtime", "live", "whisper", "transcribe", "tts", "embedding",
            "dall-e", "image", "sora", "moderation", "audio", "babbage", "davinci", "codex",
        ]
        let text = all.filter { id in
            let l = id.lowercased()
            if excludedTokens.contains(where: { l.contains($0) }) { return false }
            return l.hasPrefix("gpt-") || l.hasPrefix("o1") || l.hasPrefix("o3") || l.hasPrefix("o4")
                || l.hasPrefix("chatgpt") || !all.contains(where: { $0.hasPrefix("gpt-") })
        }.sorted { a, b in
            let aDated = a.range(of: #"20\d{2}-\d{2}-\d{2}"#, options: .regularExpression) != nil
            let bDated = b.range(of: #"20\d{2}-\d{2}-\d{2}"#, options: .regularExpression) != nil
            if aDated != bDated { return !aDated }
            return a.localizedStandardCompare(b) == .orderedDescending
        }
        return (realtime, text.isEmpty ? all : text)
    }

    nonisolated static func parseSonioxModels(_ data: Data) -> (realtime: [String], all: [String]) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["models"] as? [[String: Any]] else { return ([], []) }
        var rt: [String] = []
        var all: [String] = []
        var seen = Set<String>()
        for item in list {
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, seen.insert(id).inserted else { continue }
            all.append(id)
            let mode = (item["transcription_mode"] as? String)?.lowercased() ?? ""
            if mode == "real_time" || id.lowercased().contains("-rt-") || id.lowercased().hasPrefix("stt-rt") {
                rt.append(id)
            }
        }
        let sortDesc: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedDescending }
        return (rt.sorted(by: sortDesc), all.sorted(by: sortDesc))
    }

    nonisolated static func parseDeepgramModels(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stt = json["stt"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var streaming: [String] = []
        for item in stt {
            let isStreaming = (item["streaming"] as? Bool) ?? true
            guard isStreaming else { continue }
            let name = ((item["canonical_name"] as? String) ?? (item["name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && seen.insert(name).inserted {
                streaming.append(name)
            }
        }
        return streaming.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
    }

    nonisolated static func parseGeminiModels(_ data: Data) -> (live: [String], text: [String], all: [String]) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return ([], [], []) }
        var live: [String] = []
        var text: [String] = []
        var all: [String] = []
        var seen = Set<String>()
        for item in models {
            guard let rawName = item["name"] as? String else { continue }
            let id = rawName.hasPrefix("models/") ? String(rawName.dropFirst(7)) : rawName
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            all.append(id)
            let methods = (item["supportedGenerationMethods"] as? [String]) ?? []
            let lower = id.lowercased()
            if methods.contains("bidiGenerateContent") || lower.contains("live") {
                live.append(id)
            }
            if methods.contains("generateContent") && lower.contains("gemini") && !lower.contains("embedding") {
                text.append(id)
            }
        }
        let sortDesc: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedDescending }
        return (live.sorted(by: sortDesc), text.sorted(by: sortDesc), all.sorted(by: sortDesc))
    }

    // MARK: Network Fetchers

    func fetchOpenAI(base: String, key: String) async {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { openAIStatus = "请先填入 OpenAI API Key"; return }
        guard let url = URL(string: "\(base)/v1/models") else { openAIStatus = "服务地址无效"; return }
        openAILoading = true
        openAIStatus = nil
        defer { openAILoading = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                openAIStatus = code == 401 || code == 403 ? "API Key 无效或无权访问（HTTP \(code)）" : "获取失败（HTTP \(code)）"
                return
            }
            let ids = Self.parseOpenAICompatibleModels(data)
            guard !ids.isEmpty else { openAIStatus = "接口未返回模型列表"; return }
            applyOpenAI(ids)
            UserDefaults.standard.set(ids, forKey: CacheKey.openAIAll)
            openAIStatus = "✓ 已获取 \(ids.count) 个模型（实时语音 \(openAIRealtimeModels.count) 个，文字 \(openAITextModels.count) 个）"
        } catch {
            openAIStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    func fetchSoniox(key: String) async {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { sonioxStatus = "请先填入 Soniox API Key"; return }
        guard let url = URL(string: "https://api.soniox.com/v1/models") else { return }
        sonioxLoading = true
        sonioxStatus = nil
        defer { sonioxLoading = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                sonioxStatus = code == 401 || code == 403 ? "Soniox Key 无效或未开通（HTTP \(code)）" : "获取失败（HTTP \(code)）"
                return
            }
            let parsed = Self.parseSonioxModels(data)
            guard !parsed.all.isEmpty else { sonioxStatus = "未返回可用模型"; return }
            sonioxRealtimeModels = parsed.realtime
            sonioxAllModels = parsed.all
            UserDefaults.standard.set(parsed.realtime, forKey: CacheKey.sonioxRT)
            UserDefaults.standard.set(parsed.all, forKey: CacheKey.sonioxAll)
            sonioxStatus = "✓ 已获取 \(parsed.realtime.count) 个实时模型（共 \(parsed.all.count) 个）"
        } catch {
            sonioxStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    func fetchDeepgram(key: String) async {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { deepgramStatus = "请先填入 Deepgram Key"; return }
        guard let url = URL(string: "https://api.deepgram.com/v1/models") else { return }
        deepgramLoading = true
        deepgramStatus = nil
        defer { deepgramLoading = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Token \(cleanKey)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                deepgramStatus = code == 401 || code == 403 ? "Deepgram Key 无效（HTTP \(code)）" : "获取失败（HTTP \(code)）"
                return
            }
            let models = Self.parseDeepgramModels(data)
            guard !models.isEmpty else { deepgramStatus = "未返回流式识别模型"; return }
            deepgramModels = models
            UserDefaults.standard.set(models, forKey: CacheKey.deepgram)
            deepgramStatus = "✓ 已获取 \(models.count) 个流式识别模型"
        } catch {
            deepgramStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    func fetchGemini(key: String) async {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { geminiStatus = "请先填入 Gemini Key"; return }
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200") else { return }
        geminiLoading = true
        geminiStatus = nil
        defer { geminiLoading = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(cleanKey, forHTTPHeaderField: "x-goog-api-key")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                geminiStatus = code == 400 || code == 401 || code == 403 ? "Gemini Key 无效（HTTP \(code)）" : "获取失败（HTTP \(code)）"
                return
            }
            let parsed = Self.parseGeminiModels(data)
            guard !parsed.all.isEmpty else { geminiStatus = "未返回模型列表"; return }
            geminiLiveModels = parsed.live
            geminiTextModels = parsed.text
            geminiAllModels = parsed.all
            UserDefaults.standard.set(parsed.live, forKey: CacheKey.geminiLive)
            UserDefaults.standard.set(parsed.text, forKey: CacheKey.geminiText)
            UserDefaults.standard.set(parsed.all, forKey: CacheKey.geminiAll)
            geminiStatus = "✓ 已获取 \(parsed.all.count) 个模型（实时 \(parsed.live.count) 个，文字 \(parsed.text.count) 个）"
        } catch {
            geminiStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    func fetchCustomMT(base: String, key: String, fallbackBase: String, fallbackKey: String) async {
        let rawBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanBase = rawBase.isEmpty ? fallbackBase : rawBase
        while cleanBase.hasSuffix("/") { cleanBase.removeLast() }
        if cleanBase.hasSuffix("/v1") { cleanBase.removeLast(3) }
        let rawKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = rawKey.isEmpty ? fallbackKey.trimmingCharacters(in: .whitespacesAndNewlines) : rawKey
        guard !cleanKey.isEmpty else { customMTStatus = "请先填入对应的 API Key"; return }
        guard let url = URL(string: "\(cleanBase)/v1/models") else { customMTStatus = "意译地址无效"; return }
        customMTLoading = true
        customMTStatus = nil
        defer { customMTLoading = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                customMTStatus = "获取失败（HTTP \(code)）"
                return
            }
            let ids = Self.parseOpenAICompatibleModels(data)
            guard !ids.isEmpty else { customMTStatus = "未返回模型列表"; return }
            customMTModels = ids
            UserDefaults.standard.set(ids, forKey: CacheKey.customMT)
            customMTStatus = "✓ 已获取 \(ids.count) 个模型"
        } catch {
            customMTStatus = "获取失败：\(error.localizedDescription)"
        }
    }

    func fetchFishVoices(key: String) async {
        fishLoading = true
        fishStatus = nil
        defer { fishLoading = false }
        do {
            let list = try await FishAudioService.listMyVoices(key: key)
            fishVoices = list
            if let data = try? JSONEncoder().encode(list) {
                UserDefaults.standard.set(data, forKey: CacheKey.fishVoices)
            }
            fishStatus = list.isEmpty
                ? "✓ Key 有效，账号里还没有自定义音色（可直接在下方录 10 秒创建）"
                : "✓ 已拉取 \(list.count) 个我的音色"
        } catch {
            fishStatus = "✕ \(error.localizedDescription)"
        }
    }

    func rememberFishVoice(_ item: FishVoiceItem) {
        fishVoices.removeAll { $0.id == item.id }
        fishVoices.insert(item, at: 0)
        if let data = try? JSONEncoder().encode(fishVoices) {
            UserDefaults.standard.set(data, forKey: CacheKey.fishVoices)
        }
    }
}

/// Remembers each customer phone number's chosen language across calls.
enum CallLanguageMemory {
    private static let key = "ai.languageByNumber"

    static func normalizedKey(for number: String?) -> String? {
        guard let number else { return nil }
        let norm = ContactStore.normalized(number)
        guard !norm.isEmpty else { return nil }
        return norm.count >= 7 ? String(norm.suffix(9)) : norm
    }

    static func language(for number: String?) -> CallLanguage? {
        guard let k = normalizedKey(for: number),
              let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: String],
              let id = dict[k] else { return nil }
        return CallLanguage.find(id)
    }

    static func remember(_ language: CallLanguage, for number: String?) {
        guard let k = normalizedKey(for: number), !language.id.contains("Chinese") else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        dict[k] = language.id
        UserDefaults.standard.set(dict, forKey: key)
    }
}

/// The AI key in Application Support, readable only by this user (0600) and excluded from backups.
enum KeyFile {
    private static func url(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DJOneHub/\(name)")
    }
    private static var url: URL { url("ai-call.key") }

    private static func writeAtomic(_ trimmed: String, to path: URL) {
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: path)
            return
        }
        let dir = path.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var tmp = dir.appendingPathComponent(".\(path.lastPathComponent).tmp-\(UUID().uuidString)")
        let data = Data(trimmed.utf8)
        guard FileManager.default.createFile(
            atPath: tmp.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else { return }
        var excl = URLResourceValues()
        excl.isExcludedFromBackup = true
        try? tmp.setResourceValues(excl)
        if rename(tmp.path, path.path) != 0 {
            try? FileManager.default.removeItem(at: tmp)
            return
        }
        var target = path
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try? target.setResourceValues(excl)
    }

    static func read(_ name: String) -> String? {
        guard let text = try? String(contentsOf: url(name), encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static func write(_ key: String, name: String) {
        writeAtomic(key.trimmingCharacters(in: .whitespacesAndNewlines), to: url(name))
    }

    static func read() -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static func write(_ key: String) {
        writeAtomic(key.trimmingCharacters(in: .whitespacesAndNewlines), to: url)
    }
}

enum Keychain {
    private static let service = "com.jamie.djonehub.notifier.ai"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Languages

struct CallLanguage: Identifiable, Hashable {
    let id: String
    let name: String

    static let all: [CallLanguage] = [
        ("English", "英语"), ("Japanese", "日语"), ("Korean", "韩语"), ("German", "德语"),
        ("French", "法语"), ("Spanish", "西班牙语"), ("Italian", "意大利语"), ("Portuguese", "葡萄牙语"),
        ("Russian", "俄语"), ("Dutch", "荷兰语"), ("Polish", "波兰语"), ("Turkish", "土耳其语"),
        ("Arabic", "阿拉伯语"), ("Hebrew", "希伯来语"), ("Thai", "泰语"), ("Vietnamese", "越南语"),
        ("Indonesian", "印尼语"), ("Malay", "马来语"), ("Hindi", "印地语"), ("Swedish", "瑞典语"),
        ("Norwegian", "挪威语"), ("Danish", "丹麦语"), ("Finnish", "芬兰语"), ("Greek", "希腊语"),
        ("Czech", "捷克语"), ("Hungarian", "匈牙利语"), ("Romanian", "罗马尼亚语"), ("Ukrainian", "乌克兰语"),
        ("Cantonese", "粤语"), ("Mandarin Chinese", "普通话"),
    ].map { CallLanguage(id: $0.0, name: $0.1) }

    static func find(_ id: String) -> CallLanguage { all.first { $0.id == id } ?? all[0] }

    /// ISO 639-1 code for STT / translation APIs.
    var code: String {
        let codes = [
            "English": "en", "Japanese": "ja", "Korean": "ko", "German": "de", "French": "fr",
            "Spanish": "es", "Italian": "it", "Portuguese": "pt", "Russian": "ru", "Dutch": "nl",
            "Polish": "pl", "Turkish": "tr", "Arabic": "ar", "Hebrew": "he", "Thai": "th",
            "Vietnamese": "vi", "Indonesian": "id", "Malay": "ms", "Hindi": "hi", "Swedish": "sv",
            "Norwegian": "no", "Danish": "da", "Finnish": "fi", "Greek": "el", "Czech": "cs",
            "Hungarian": "hu", "Romanian": "ro", "Ukrainian": "uk", "Cantonese": "zh",
            "Mandarin Chinese": "zh",
        ]
        return codes[id] ?? "en"
    }

    /// Natural, crisp ~0.5 s pickup greeting in the customer's language so they
    /// immediately hear a live human voice when answering instead of dead air.
    var defaultPickupGreeting: String {
        switch id {
        case "Japanese": return "もしもし！"
        case "Korean": return "여보세요!"
        case "German": return "Hallo!"
        case "French": return "Allô !"
        case "Spanish": return "¡Hola!"
        case "Italian": return "Pronto!"
        case "Portuguese": return "Alô!"
        case "Russian": return "Алло!"
        case "Arabic": return "ألو!"
        case "Cantonese": return "喂，你好！"
        case "Mandarin Chinese": return "喂，你好！"
        default: return "Hello!"
        }
    }

    func resolvedPickupGreeting(custom: String) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultPickupGreeting : trimmed
    }

    static func byScript(_ text: String) -> CallLanguage? {
        var counts: [String: Int] = [:]
        for u in text.unicodeScalars {
            let lang: String?
            switch u.value {
            case 0x3040 ... 0x30FF: lang = "Japanese"
            case 0xAC00 ... 0xD7AF, 0x1100 ... 0x11FF: lang = "Korean"
            case 0x0E00 ... 0x0E7F: lang = "Thai"
            case 0x0600 ... 0x06FF: lang = "Arabic"
            case 0x0590 ... 0x05FF: lang = "Hebrew"
            case 0x0370 ... 0x03FF: lang = "Greek"
            case 0x0900 ... 0x097F: lang = "Hindi"
            case 0x0400 ... 0x04FF: lang = "Cyrillic"
            case 0x4E00 ... 0x9FFF: lang = "Han"
            default: lang = nil
            }
            if let lang { counts[lang, default: 0] += 1 }
        }
        guard let top = counts.max(by: { $0.value < $1.value }), top.value >= 2 else { return nil }
        switch top.key {
        case "Han": return counts["Japanese"] != nil ? find("Japanese") : find("Mandarin Chinese")
        case "Cyrillic":
            return text.contains(where: { "іїєґІЇЄҐ".contains($0) }) ? find("Ukrainian") : find("Russian")
        default: return find(top.key)
        }
    }

    private static let byCountry: [String: String] = [
        "US": "English", "CA": "English", "GB": "English", "IE": "English", "AU": "English", "NZ": "English",
        "SG": "English", "PH": "English", "IN": "English", "PK": "English", "NG": "English", "KE": "English",
        "ZA": "English", "DE": "German", "AT": "German", "CH": "German", "FR": "French", "BE": "French",
        "MA": "French", "IT": "Italian", "ES": "Spanish", "MX": "Spanish", "AR": "Spanish", "CL": "Spanish",
        "CO": "Spanish", "PE": "Spanish", "PT": "Portuguese", "BR": "Portuguese", "NL": "Dutch", "PL": "Polish",
        "TR": "Turkish", "RU": "Russian", "KZ": "Russian", "UA": "Ukrainian", "JP": "Japanese", "KR": "Korean",
        "TH": "Thai", "VN": "Vietnamese", "ID": "Indonesian", "MY": "Malay", "AE": "Arabic", "SA": "Arabic",
        "QA": "Arabic", "KW": "Arabic", "EG": "Arabic", "IL": "Hebrew", "SE": "Swedish", "NO": "Norwegian",
        "DK": "Danish", "FI": "Finnish", "GR": "Greek", "CZ": "Czech", "HU": "Hungarian", "RO": "Romanian",
        "HK": "Cantonese", "MO": "Cantonese", "TW": "Mandarin Chinese", "CN": "Mandarin Chinese",
    ]

    static func preferred(for number: String?) -> CallLanguage {
        if let saved = CallLanguageMemory.language(for: number) { return saved }
        let guessed = guess(for: number)
        return guessed.id == "Mandarin Chinese" ? find("English") : guessed
    }

    static func guess(for number: String?) -> CallLanguage {
        var digits = (number ?? "").filter { $0.isNumber || $0 == "+" }
        if digits.hasPrefix("00") { digits = "+" + digits.dropFirst(2) }
        guard digits.hasPrefix("+") else { return find("English") }
        let body = digits.dropFirst()
        let match = DialCountry.all
            .filter { body.hasPrefix($0.code) }
            .max { $0.code.count < $1.code.count }
        return find(match.flatMap { byCountry[$0.iso] } ?? "English")
    }
}

// MARK: - Audio helpers

enum PCM {
    /// 8 kHz -> 24 kHz, linear interpolation.
    static func up3(_ data: Data) -> Data {
        let n = data.count / 2
        guard n > 0 else { return Data() }
        var out = [Int16](repeating: 0, count: n * 3)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n {
                let a = Int(Int16(littleEndian: s[i]))
                let b = i + 1 < n ? Int(Int16(littleEndian: s[i + 1])) : a
                out[i * 3] = Int16(a)
                out[i * 3 + 1] = Int16((a * 2 + b) / 3)
                out[i * 3 + 2] = Int16((a + b * 2) / 3)
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    /// 24 kHz -> 8 kHz, averaging each group of three.
    static func down3(_ data: Data) -> Data {
        let n = data.count / 2 / 3
        guard n > 0 else { return Data() }
        var out = [Int16](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n {
                let sum = Int(Int16(littleEndian: s[i * 3])) + Int(Int16(littleEndian: s[i * 3 + 1]))
                    + Int(Int16(littleEndian: s[i * 3 + 2]))
                out[i] = Int16(sum / 3)
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    /// Normalized RMS energy (0.0 – 1.0) of little-endian PCM16 audio.
    static func rms16(_ data: Data) -> Double {
        let n = data.count / 2
        guard n > 0 else { return 0 }
        var sum = 0.0
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n {
                let v = Double(Int16(littleEndian: s[i])) / 32_768.0
                sum += v * v
            }
        }
        return sqrt(sum / Double(n))
    }
}

/// Thread-safe boolean flag shared between UI (@MainActor) and audio capture queue.
final class AtomicBool: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool
    init(_ initial: Bool) { flag = initial }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

// MARK: - Realtime WebSocket session (fallback + Gemini alternative)

final class RealtimeVoiceSession: NSObject, @unchecked Sendable {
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
    private var awaitingFirstAudio = false

    private var task: URLSessionWebSocketTask?
    private let queue = DispatchQueue(label: "djonehub.ai.realtime")
    private var pending = Data()
    private var pending24k = Data()
    private var closed = false
    private var leftover = Data()
    private var baseInstructions = ""
    private var sessionConfig: [String: Any] = [:]
    private var updateSent = false
    private var ready = false
    private var queuedResponse: [String: Any]?
    private var answerAfterCurrent = false
    /// Coalesces multi-item Realtime responses so `onSaid` fires once per turn.
    private var responseTranscriptParts: [String] = []
    /// Coalesces multi-pause transcriptions during long-sentence hold into ONE `onHeard` bubble.
    private var longHoldActive = false
    private var pendingHoldRelease = false
    private var longHoldHeardParts: [String] = []
    private var holdFlushGen: UInt64 = 0
    private static let harmlessErrors: Set<String> = [
        "response_cancel_not_active",
        "input_audio_buffer_commit_empty",
        "conversation_already_has_active_response",
    ]

    func connect(base: String, model: String, key: String, session: [String: Any]) {
        let wsBase = base.replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
        guard let url = URL(string: "\(wsBase)/v1/realtime?model=\(model)") else {
            onError?("AI 地址无效")
            return
        }
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let task = URLSession.shared.webSocketTask(with: request)
            self.task = task
            self.baseInstructions = session["instructions"] as? String ?? ""
            self.sessionConfig = session
            task.resume()
            self.receive()
            self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.closed, !self.updateSent else { return }
                self.updateSent = true
                self.send(["type": "session.update", "session": self.sessionConfig])
            }
            self.queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, !self.closed, !self.ready else { return }
                AICallLog.write("\(self.tag) no session.updated after 6s, going ahead")
                self.ready = true
                if let r = self.queuedResponse { self.queuedResponse = nil; self.send(r) }
            }
        }
    }

    func appendAudio8k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.pending.append(pcm)
            guard self.pending.count >= 640 else { return } // 40 ms
            let chunk = PCM.up3(self.pending)
            self.pending.removeAll(keepingCapacity: true)
            self.send(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()])
        }
    }

    func appendAudio24k(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.pending24k.append(pcm)
            guard self.pending24k.count >= 1_920 else { return } // 40 ms
            let chunk = self.pending24k
            self.pending24k.removeAll(keepingCapacity: true)
            self.send(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()])
        }
    }

    func updateInstructions(_ text: String) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.baseInstructions = text
            self.sessionConfig["instructions"] = text
            if self.updateSent {
                self.send(["type": "session.update",
                           "session": ["type": "realtime", "instructions": text] as [String: Any]])
            }
        }
    }

    /// Updates inbound STT language lock mid-call when customer language changes.
    func setInputTranscriptionLanguage(_ code: String?) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            var audioCfg = (self.sessionConfig["audio"] as? [String: Any]) ?? [:]
            var inputCfg = (audioCfg["input"] as? [String: Any]) ?? [:]
            var tr = (inputCfg["transcription"] as? [String: Any]) ?? ["model": "gpt-4o-transcribe"]
            if let code, !code.isEmpty {
                tr["language"] = code
            } else {
                tr.removeValue(forKey: "language")
            }
            inputCfg["transcription"] = tr
            audioCfg["input"] = inputCfg
            self.sessionConfig["audio"] = audioCfg
            guard self.updateSent else { return }
            AICallLog.write("\(self.tag) realtime: input transcription language -> \(code ?? "auto")")
            self.send([
                "type": "session.update",
                "session": [
                    "type": "realtime",
                    "audio": ["input": ["transcription": tr]],
                ] as [String: Any],
            ])
        }
    }

    func addContextNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.send([
                "type": "conversation.item.create",
                "item": [
                    "type": "message",
                    "role": "system",
                    "content": [
                        ["type": "input_text", "text": trimmed],
                    ],
                ] as [String: Any],
            ])
        }
    }

    func setLongUtteranceHold(_ active: Bool) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.ready else { return }
            self.longHoldActive = active
            if active {
                self.pendingHoldRelease = false
                self.holdFlushGen &+= 1
            } else {
                self.pendingHoldRelease = true
                self.holdFlushGen &+= 1
                let gen = self.holdFlushGen
                self.queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, !self.closed, self.holdFlushGen == gen else { return }
                    self.flushLongHoldHeardIfNeeded()
                }
            }
            var td: [String: Any]
            if let audio = self.sessionConfig["audio"] as? [String: Any],
               let input = audio["input"] as? [String: Any],
               let existing = input["turn_detection"] as? [String: Any] {
                td = existing
            } else {
                td = [
                    "type": "server_vad",
                    "threshold": 0.5,
                    "prefix_padding_ms": 260,
                    "silence_duration_ms": 400,
                    "interrupt_response": false,
                ]
            }
            td["create_response"] = !active
            self.send([
                "type": "session.update",
                "session": [
                    "type": "realtime",
                    "audio": ["input": ["turn_detection": td]],
                ] as [String: Any],
            ])
            if !active {
                self.send(["type": "input_audio_buffer.commit"])
                self.send([
                    "type": "response.create",
                    "response": [
                        "instructions": self.baseInstructions
                            + "\n\nRight now: The speaker just finished a longer multi-part explanation. Organize their full intended meaning cleanly (drop fillers, pauses, and self-corrections) and deliver ONE smooth, coherent spoken translation while keeping every number, price, date, and condition exact.",
                    ] as [String: Any],
                ])
            }
        }
    }

    func requestResponse(_ extra: String? = nil) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            var response: [String: Any] = [:]
            if let extra { response["instructions"] = self.baseInstructions + "\n\nRight now: " + extra }
            let event: [String: Any] = ["type": "response.create", "response": response]
            if self.ready { self.send(event) } else { self.queuedResponse = event }
        }
    }

    func close() {
        queue.async { [weak self] in
            self?.terminateOnQueue()
        }
    }

    private func terminateOnQueue() {
        closed = true
        ready = false
        longHoldActive = false
        pendingHoldRelease = false
        holdFlushGen &+= 1
        longHoldHeardParts.removeAll()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private func send(_ event: [String: Any]) {
        guard !closed,
              let data = try? JSONSerialization.data(withJSONObject: event),
              let text = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(text)) { [weak self] error in
            guard let error, let self else { return }
            self.queue.async {
                guard !self.closed else { return }
                self.onError?("AI 连接断开：\(error.localizedDescription)")
            }
        }
    }

    private func receive() {
        let currentTask = task
        currentTask?.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.closed, self.task === currentTask else { return }
                switch result {
                case .failure(let error):
                    self.terminateOnQueue()
                    self.onError?("AI 连接失败：\(error.localizedDescription)")
                case .success(let message):
                    if case .string(let text) = message { self.handle(text) }
                    if case .data(let data) = message, let text = String(data: data, encoding: .utf8) { self.handle(text) }
                    self.receive()
                }
            }
        }
    }

    /// Runs strictly on `queue`.
    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        if !type.hasSuffix(".delta") { AICallLog.write("\(tag) " + (type == "error" ? "error \(text.prefix(300))" : type)) }
        switch type {
        case "response.created":
            responseTranscriptParts.removeAll(keepingCapacity: true)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            if let d = event["delta"] as? String, !d.isEmpty { onSaidDelta?(d) }
        case "conversation.item.input_audio_transcription.delta":
            if let d = event["delta"] as? String, !d.isEmpty { onHeardDelta?(d) }
        case "session.created":
            if !updateSent {
                updateSent = true
                send(["type": "session.update", "session": sessionConfig])
            }
        case "session.updated":
            if !ready {
                ready = true
                if let r = queuedResponse { queuedResponse = nil; send(r) }
            }
        case "response.output_audio.delta", "response.audio.delta":
            if awaitingFirstAudio { awaitingFirstAudio = false; AICallLog.write("\(tag) first audio") }
            if let b64 = event["delta"] as? String, var pcm = Data(base64Encoded: b64) {
                if !leftover.isEmpty { pcm = leftover + pcm; leftover.removeAll() }
                if pcm.count % 2 == 1 { leftover = pcm.suffix(1); pcm.removeLast() }
                onAudio?(pcm)
            }
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            if let t = (event["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                responseTranscriptParts.append(t)
            }
        case "conversation.item.input_audio_transcription.completed":
            if let t = (event["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                if longHoldActive {
                    longHoldHeardParts.append(t)
                } else if pendingHoldRelease {
                    longHoldHeardParts.append(t)
                    flushLongHoldHeardIfNeeded()
                } else {
                    onHeard?(t)
                }
            }
        case "input_audio_buffer.speech_started":
            onSpeechStarted?()
        case "input_audio_buffer.speech_stopped":
            awaitingFirstAudio = true
            onSpeechStopped?()
        case "response.done":
            if pendingHoldRelease {
                flushLongHoldHeardIfNeeded()
            }
            if !responseTranscriptParts.isEmpty {
                let merged = responseTranscriptParts.joined(separator: " ")
                responseTranscriptParts.removeAll(keepingCapacity: true)
                onSaid?(merged)
            }
            if answerAfterCurrent, !closed {
                answerAfterCurrent = false
                send(["type": "response.create", "response": [:] as [String: Any]])
            }
        case "error":
            let err = event["error"] as? [String: Any]
            let msg = (err?["message"] as? String) ?? "未知错误"
            let code = (err?["code"] as? String) ?? ""
            let message = msg.lowercased()
            if code == "conversation_already_has_active_response" || message.contains("active response in progress") {
                answerAfterCurrent = true
            } else if Self.harmlessErrors.contains(code) {
                break
            } else if ready {
                AICallLog.write("\(tag) non-fatal error \(code): \(msg)")
            } else {
                terminateOnQueue()
                onError?("AI 出错：\(msg)")
            }
        default:
            break
        }
    }

    private func flushLongHoldHeardIfNeeded() {
        pendingHoldRelease = false
        holdFlushGen &+= 1
        guard !longHoldHeardParts.isEmpty else { return }
        let merged = longHoldHeardParts.joined(separator: " ")
        longHoldHeardParts.removeAll(keepingCapacity: true)
        if !merged.isEmpty { onHeard?(merged) }
    }

    /// Builds OpenAI Realtime session config (used for both WebRTC `/v1/realtime/calls`
    /// and WebSocket `/v1/realtime`).
    /// - `sourceLanguage`: explicit ISO-639-1 lock (e.g. `"zh"` on user mic!) so
    ///   Chinese is never misheard as Japanese/Russian.
    /// - `fastServerVAD`: uses responsive 280 ms server_vad for live interpreting
    ///   instead of multi-second semantic_vad.
    static func config(
        model: String? = nil,
        instructions: String,
        voice: String,
        interrupt: Bool,
        transcribe: Bool = true,
        sourceLanguage: String? = nil,
        transcriptionPrompt: String? = nil,
        noiseReduction: String? = nil,
        fastServerVAD: Bool = false,
        vadPrefixMs: Int = 260,
        vadSilenceMs: Int = 400,
        eagerness: String = "high",
        forWebRTC: Bool = false
    ) -> [String: Any] {
        var input: [String: Any] = [:]
        if !forWebRTC {
            input["format"] = ["type": "audio/pcm", "rate": 24_000]
        }
        if fastServerVAD {
            // Note: keep threshold at 0.5 (exact IEEE-754 binary float) so
            // JSONSerialization never emits 17-digit decimals rejected by OpenAI.
            input["turn_detection"] = [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": vadPrefixMs,
                "silence_duration_ms": vadSilenceMs,
                "create_response": true,
                "interrupt_response": interrupt,
            ] as [String: Any]
        } else {
            input["turn_detection"] = [
                "type": "semantic_vad",
                "eagerness": eagerness,
                "create_response": true,
                "interrupt_response": interrupt,
            ] as [String: Any]
        }
        if let nr = noiseReduction {
            input["noise_reduction"] = ["type": nr]
        }
        if transcribe {
            var tr: [String: Any] = ["model": "gpt-4o-transcribe"]
            if let lang = sourceLanguage, !lang.isEmpty { tr["language"] = lang }
            if let prompt = transcriptionPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
                tr["prompt"] = prompt
            }
            input["transcription"] = tr
        }
        var output: [String: Any] = ["voice": voice]
        if !forWebRTC {
            output["format"] = ["type": "audio/pcm", "rate": 24_000]
        }
        var sess: [String: Any] = [
            "type": "realtime",
            "instructions": instructions,
            "output_modalities": ["audio"],
            "audio": ["input": input, "output": output],
        ]
        if let model, forWebRTC {
            sess["model"] = model
        }
        return sess
    }
}

// MARK: - Assistant

/// One entry in the live call log.
struct AICaption: Identifiable, Equatable {
    enum Speaker { case them, me, ai, note, digest }
    let id = UUID()
    let speaker: Speaker
    var text: String
    /// For `.them` and `.ai`: Chinese translation.
    var chinese: String?
    /// For `.me` in translate mode: foreign translation spoken to the caller.
    var translation: String?
    var timestamp = Date()
    var live = false
}

@MainActor
final class AICallAssistant: ObservableObject {
    enum Mode: Equatable { case off, translate, agent }

    @Published private(set) var mode: Mode = .off
    @Published private(set) var captions: [AICaption] = []
    @Published var language: CallLanguage = CallLanguage.find("English")
    @Published private(set) var status = ""
    @Published private(set) var phase = ""
    @Published private(set) var liveSummary: StructuredCallSummary?
    @Published private(set) var isSummarizing = false
    @Published private(set) var summaryError: String?
    @Published private(set) var summary: String?
    @Published private(set) var latestCustomerDigest: CustomerTurnDigest?
    @Published private(set) var isDigestingCustomerTurn = false
    @Published private(set) var previousCall: AICallRecord?
    @Published private(set) var lastError: String?
    @Published private(set) var directMicPassthrough = false
    @Published private(set) var holdingLongSentence = false
    @Published private(set) var activeEngineBadge = ""
    @Published var autoLanguage: Bool = AICallSettings.shared.autoDetectLanguage {
        didSet { AICallSettings.shared.autoDetectLanguage = autoLanguage }
    }

    var pendingGoal: String?
    var pendingLanguage: CallLanguage?
    var pendingTranslate = false

    private var sessions: [any VoiceAISession] = []
    private weak var audio: VoiceAudioService?
    private var callID: String?
    private var goal = ""
    private let settings = AICallSettings.shared
    private let headsetFlag = AtomicBool(false)
    private let customerDigestVoiceFlag = AtomicBool(false)

    // Rolling summary scheduling state
    private var settledTurnsSinceSummary = 0
    private var lastSummaryAt: Date = .distantPast
    private var summaryTask: Task<Void, Never>?
    private var autoDetectedOnce = false

    // Customer turn-end digest state (auto-summarizes customer monologue right when they pause)
    private var customerTurnCaptionIDs: [UUID] = []
    private var customerTurnSpeaking = false
    private var customerTurnTimer: Task<Void, Never>?
    private var customerDigestTask: Task<Void, Never>?
    private var customerDigestSpeakTask: Task<Void, Never>?

    // Strict FIFO queues preventing late translations from attaching to the NEXT sentence!
    private var inboundAwaitingChinese: [UUID] = []
    private var outboundAwaitingTranslation: [UUID] = []

    var isOn: Bool { mode != .off }

    // MARK: Natural Human Interpreter & ASR Prompts

    static func outboundTranscriptionPrompt(ownerName: String, glossary: String) -> String {
        var parts = [
            "请严格使用简体中文转写普通话电话语音（绝不使用繁体字或粤语，忽略背景杂音）。说话人可能带地方口音、平翘舌或前后鼻音不明显，请按真实意思准确转写。",
        ]
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !owner.isEmpty { parts.append("说话人称呼：\(owner)。") }
        let g = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !g.isEmpty { parts.append("常用词、人名、公司名与口音提示：\(g)。") }
        return parts.joined(separator: " ")
    }

    static func inboundTranscriptionPrompt(language: String, ownerName: String, glossary: String) -> String {
        var parts = [
            "Live 8 kHz phone call in natural spoken \(language). The caller may have a regional or non-native accent and use slang, contractions, or idioms. Transcribe faithfully in \(language) only.",
        ]
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !owner.isEmpty { parts.append("Client name: \(owner).") }
        let g = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !g.isEmpty { parts.append("Names/vocabulary/context: \(g).") }
        return parts.joined(separator: " ")
    }

    static func interpreterBase(ownerName: String, glossary: String = "") -> String {
        let nameHint = ownerName.trimmingCharacters(in: .whitespaces).isEmpty
            ? ""
            : " Your client's name is \(ownerName.trimmingCharacters(in: .whitespaces)); never mispronounce or alter it."
        let glossaryClean = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        let glossaryHint = glossaryClean.isEmpty
            ? ""
            : " Key names, domain terms, or accent context for this call: \(glossaryClean)."
        return """
        You are a warm, natural, native-level human phone interpreter.\(nameHint)\(glossaryHint) \
        CRITICAL RULES: \
        (1) Speak ONLY one direct translation per turn in first person — NEVER say "Okay, let me translate that", \
        "Sure", "Here is the translation", greetings, commentary, or "he said". \
        (2) System messages labeled "[Context only]" are background from the other side of the phone call to help \
        you resolve accents, slang, and homophones — NEVER translate, acknowledge, or reply to context notes. \
        (3) Sound like a real friendly human talking naturally on a phone call: relaxed conversational speed, \
        contractions, everyday phrasing, natural emotion matching the speaker — NEVER stiff, robotic, or word-for-word.
        """
    }

    static func inboundPrompt(ownerName: String, glossary: String = "") -> String {
        interpreterBase(ownerName: ownerName, glossary: glossary) + """

        The caller is speaking over a narrowband phone line and may have a strong regional or non-native accent \
        (e.g. British, Australian, Indian, European, African, Southeast Asian, Southern US) and may use slang, \
        idioms, phrasal verbs, or casual street/business expressions. \
        Listen closely to the audio AND use the conversation context to understand what they REALLY mean, then \
        translate the true intended meaning and slang sense into natural, everyday spoken Simplified Chinese \
        (Mandarin) — NEVER translate idioms literally (e.g. "ballpark figure" -> "大概报价", "cut me some slack" \
        -> "通融一下", "all good / no worries" -> "没事儿/没问题"). \
        Keep all names, numbers, prices, dates and times exact. \
        IMPORTANT: If a critical word, number, price, or name is genuinely too muffled or garbled on the phone line \
        to be sure, do NOT guess or invent a different meaning — translate the clear part and briefly add \
        "（刚才那个词没太听清）" so your client knows to double-check.
        """
    }

    static func outboundPrompt(ownerName: String, language lang: String, glossary: String = "") -> String {
        interpreterBase(ownerName: ownerName, glossary: glossary) + """

        Your client speaks Mandarin Chinese casually on the phone and may have a regional Chinese accent \
        (e.g. softer consonants, mixed z/zh, c/ch, s/sh, n/l, f/h, or in/ing), speak fast, pause, say "这个/那个/嗯", \
        or rephrase mid-sentence. \
        Listen carefully to the actual audio AND the conversation context (especially what the caller just asked) \
        to recover what your client REALLY means — NEVER turn an accented word into out-of-context nonsense. \
        Say their real intent immediately in smooth, idiomatic, natural spoken \(lang) the way a real native \
        \(lang) speaker talks on the phone — NEVER translate literally word for word (for example, "吃饭了没有" -> \
        "Have you eaten yet?", "你说话怎么这么奇怪" -> "Why do you sound so weird?"). Drop Chinese filler words; \
        if they correct themselves, say only the final intent. Keep every fact, name, number, price, date and time \
        100% exact. Always speak \(lang) only.
        """
    }

    /// Both interpreter connections (for any of the 3 engines).
    @MainActor private final class InterpreterPair {
        let inbound: any VoiceAISession
        let outbound: any VoiceAISession
        var language: String
        let callID: String
        let engineKey: String
        let usesContinuousStream: Bool
        let label: String
        var broken = false

        init(inbound: any VoiceAISession, outbound: any VoiceAISession, language: String, callID: String,
             engineKey: String, usesContinuousStream: Bool, label: String) {
            self.inbound = inbound
            self.outbound = outbound
            self.language = language
            self.callID = callID
            self.engineKey = engineKey
            self.usesContinuousStream = usesContinuousStream
            self.label = label
        }

        func retarget(_ lang: String, ownerName: String, glossary: String, autoLanguage: Bool = false) {
            language = lang
            let code = CallLanguage.find(lang).code
            let inboundCode: String? = autoLanguage ? nil : code
            if let live = outbound as? TranslateStreamSession {
                live.setLanguage(code)
            } else if let rtc = outbound as? WebRTCVoiceSession {
                if usesContinuousStream {
                    rtc.setTranslationLanguage(code)
                } else {
                    rtc.updateInstructions(AICallAssistant.outboundPrompt(ownerName: ownerName, language: lang, glossary: glossary))
                }
            } else if let cascade = outbound as? FastCascadeSession {
                cascade.setTargetLanguage(name: lang, code: code)
            } else {
                outbound.updateInstructions(AICallAssistant.outboundPrompt(ownerName: ownerName, language: lang, glossary: glossary))
            }
            // Also update inbound STT language lock so caller recognition tracks the switched language.
            if let cascadeIn = inbound as? FastCascadeSession {
                cascadeIn.setSourceLanguage(name: lang, code: inboundCode)
            } else if let rtcIn = inbound as? WebRTCVoiceSession {
                rtcIn.setInputTranscriptionLanguage(inboundCode)
            } else if let wsIn = inbound as? RealtimeVoiceSession {
                wsIn.setInputTranscriptionLanguage(inboundCode)
            }
        }

        func setHeadsetMode(_ headset: Bool) {
            let nr = headset ? "near_field" : "far_field"
            if let liveOut = outbound as? TranslateStreamSession {
                liveOut.setNoiseReduction(nr)
            } else if let rtcOut = outbound as? WebRTCVoiceSession {
                rtcOut.setNoiseReduction(nr)
            }
        }

        func close() { inbound.close(); outbound.close() }
    }

    private var warmInterpreter: InterpreterPair?
    private var interpreterPair: InterpreterPair?
    private var webrtcUnavailable = false
    private var simultaneousUnavailable = false

    private struct PrewarmedGreeting {
        let callID: String
        let languageID: String
        let text: String
        let pcm8k: Data
        let usedClonedVoice: Bool
        let fishFallbackModel: String?
        let fishFallbackNotice: String?
    }

    private var prewarmedGreeting: PrewarmedGreeting?
    private var prewarmGreetingTask: Task<Void, Never>?
    private var greetedCallIDs: Set<String> = []
    private var anySpeechObserved = false

    private var previousCallTask: Task<Void, Never>?

    func loadPreviousCall(for number: String?, excludingID: String? = nil) {
        previousCallTask?.cancel()
        guard let number, !number.isEmpty else {
            previousCall = nil
            return
        }
        let targetCallID = excludingID
        previousCallTask = Task { [weak self] in
            let found = await AICallHistory.latestRecordAsync(matchingNumber: number, excludingID: targetCallID)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                if self.callID == nil || self.callID == targetCallID {
                    self.previousCall = found
                }
            }
        }
    }

    private func desiredEngineKey() -> String {
        if settings.usesGemini { return "gemini" }
        let fishSuffix = settings.isFishVoiceCloneReady ? "+fishclone" : ""
        if settings.translateEngine == "cascade" { return "cascade" + fishSuffix }
        let rtc = settings.useWebRTC && !webrtcUnavailable
        if settings.translateEngine == "simultaneous_webrtc" && !simultaneousUnavailable {
            return (rtc ? "simultaneous_webrtc" : "simultaneous_ws") + fishSuffix
        }
        return (rtc ? "realtime_webrtc" : "realtime_ws") + fishSuffix
    }

    private func makeFishCloneOutbound(
        language lang: String,
        owner: String,
        glossary: String,
        outASRPrompt: String,
        outNR: String,
        vad: (prefixMs: Int, silenceMs: Int)
    ) -> FastCascadeSession {
        let outCfg = FastCascadeSession.Config(
            sourceLangName: "Mandarin Chinese",
            sourceLangCode: "zh",
            targetLangName: lang,
            targetLangCode: CallLanguage.find(lang).code,
            ownerName: owner,
            glossary: glossary,
            transcriptionPrompt: outASRPrompt,
            vadPrefixMs: vad.prefixMs,
            vadSilenceMs: vad.silenceMs,
            noiseReduction: outNR,
            openAIBase: settings.trimmedBase,
            openAIKey: settings.apiKey,
            openAIVoice: settings.voice,
            sttProvider: settings.cascadeSTTProvider,
            sonioxKey: settings.sonioxKey,
            sonioxModel: settings.sonioxModel,
            deepgramKey: settings.deepgramKey,
            deepgramModel: settings.deepgramModel,
            mtBaseURL: settings.cascadeMTBaseURL,
            mtKey: settings.cascadeMTKey,
            mtModel: settings.cascadeMTModel,
            ttsProvider: "fish",
            fishKey: settings.fishKey,
            fishModel: settings.fishModel,
            fishVoiceID: settings.fishVoiceID,
            fishSpeechSpeed: settings.fishSpeechSpeed,
            cartesiaKey: settings.cartesiaKey,
            cartesiaVoiceID: settings.cartesiaVoiceID,
            elevenLabsKey: settings.elevenLabsKey,
            elevenLabsVoiceID: settings.elevenLabsVoiceID
        )
        let session = FastCascadeSession(config: outCfg)
        session.tag = "out"
        return session
    }

    private func makeInterpreter(language lang: String, callID: String) -> InterpreterPair {
        let fullEngine = desiredEngineKey()
        let useFishOutbound = settings.isFishVoiceCloneReady
        let baseEngine = fullEngine.replacingOccurrences(of: "+fishclone", with: "")
        let outNR = settings.headsetMode ? "near_field" : "far_field"
        let owner = settings.ownerName
        let glossary = settings.glossary
        let vad = settings.vadTimings
        let customerCode = autoLanguage ? nil : CallLanguage.find(lang).code
        let inASRPrompt = Self.inboundTranscriptionPrompt(language: lang, ownerName: owner, glossary: glossary)
        let outASRPrompt = Self.outboundTranscriptionPrompt(ownerName: owner, glossary: glossary)

        switch baseEngine {
        case "cascade":
            // Inbound ALWAYS uses standard AI voice (never your own cloned voice speaking back to you!)
            let inCfg = FastCascadeSession.Config(
                sourceLangName: lang,
                sourceLangCode: customerCode,
                targetLangName: "Simplified Chinese (Mandarin)",
                targetLangCode: "zh",
                ownerName: owner,
                glossary: glossary,
                transcriptionPrompt: inASRPrompt,
                vadPrefixMs: vad.prefixMs,
                vadSilenceMs: vad.silenceMs,
                noiseReduction: "far_field",
                openAIBase: settings.trimmedBase,
                openAIKey: settings.apiKey,
                openAIVoice: settings.voice,
                sttProvider: settings.cascadeSTTProvider,
                sonioxKey: settings.sonioxKey,
                sonioxModel: settings.sonioxModel,
                deepgramKey: settings.deepgramKey,
                deepgramModel: settings.deepgramModel,
                mtBaseURL: settings.cascadeMTBaseURL,
                mtKey: settings.cascadeMTKey,
                mtModel: settings.cascadeMTModel,
                ttsProvider: settings.cascadeTTSProvider,
                fishKey: "",
                fishModel: "",
                fishVoiceID: "",
                cartesiaKey: settings.cartesiaKey,
                cartesiaVoiceID: settings.cartesiaVoiceID,
                elevenLabsKey: settings.elevenLabsKey,
                elevenLabsVoiceID: settings.elevenLabsVoiceID
            )
            let outCfg = FastCascadeSession.Config(
                sourceLangName: "Mandarin Chinese",
                sourceLangCode: "zh",
                targetLangName: lang,
                targetLangCode: CallLanguage.find(lang).code,
                ownerName: owner,
                glossary: glossary,
                transcriptionPrompt: outASRPrompt,
                vadPrefixMs: vad.prefixMs,
                vadSilenceMs: vad.silenceMs,
                noiseReduction: outNR,
                openAIBase: settings.trimmedBase,
                openAIKey: settings.apiKey,
                openAIVoice: settings.voice,
                sttProvider: settings.cascadeSTTProvider,
                sonioxKey: settings.sonioxKey,
                sonioxModel: settings.sonioxModel,
                deepgramKey: settings.deepgramKey,
                deepgramModel: settings.deepgramModel,
                mtBaseURL: settings.cascadeMTBaseURL,
                mtKey: settings.cascadeMTKey,
                mtModel: settings.cascadeMTModel,
                ttsProvider: useFishOutbound ? "fish" : settings.cascadeTTSProvider,
                fishKey: settings.fishKey,
                fishModel: settings.fishModel,
                fishVoiceID: settings.fishVoiceID,
                fishSpeechSpeed: settings.fishSpeechSpeed,
                cartesiaKey: settings.cartesiaKey,
                cartesiaVoiceID: settings.cartesiaVoiceID,
                elevenLabsKey: settings.elevenLabsKey,
                elevenLabsVoiceID: settings.elevenLabsVoiceID
            )
            let inbound = FastCascadeSession(config: inCfg)
            let outbound = FastCascadeSession(config: outCfg)
            inbound.tag = "in"
            outbound.tag = "out"
            let sttTag: String
            switch outCfg.resolvedSTT {
            case .soniox:
                let m = settings.sonioxModel.trimmingCharacters(in: .whitespacesAndNewlines)
                sttTag = "Soniox \(m.isEmpty ? "stt-rt-v6" : m)"
            case .deepgram:
                let dm = settings.deepgramModel.trimmingCharacters(in: .whitespacesAndNewlines)
                sttTag = "Deepgram \(dm.isEmpty ? "nova-3" : dm)"
            case .openai: sttTag = "OpenAI 听写"
            }
            let ttsTag = useFishOutbound ? "我的音色(Fish)"
                : settings.cascadeTTSProvider == "cartesia" && !settings.cartesiaKey.isEmpty ? "Cartesia"
                : settings.cascadeTTSProvider == "elevenlabs" && !settings.elevenLabsKey.isEmpty ? "ElevenLabs"
                : "OpenAI(\(settings.voice))"
            let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                       engineKey: fullEngine, usesContinuousStream: false,
                                       label: "\(sttTag) → \(ttsTag)")
            attachWarmError(pair)
            inbound.connect()
            outbound.connect()
            return pair

        case "simultaneous_webrtc":
            let inbound = WebRTCVoiceSession(mode: .translation)
            inbound.tag = "in"
            let inSess: [String: Any] = [
                "model": "gpt-realtime-translate",
                "audio": [
                    "input": ["transcription": ["model": "gpt-realtime-whisper"], "noise_reduction": ["type": "far_field"]],
                    "output": ["language": "zh"],
                ],
            ]
            if useFishOutbound {
                let outbound = makeFishCloneOutbound(language: lang, owner: owner, glossary: glossary,
                                                     outASRPrompt: outASRPrompt, outNR: outNR, vad: vad)
                let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                           engineKey: fullEngine, usesContinuousStream: false,
                                           label: "同传 WebRTC + 我的音色(Fish)")
                attachWarmError(pair)
                inbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: inSess)
                outbound.connect()
                return pair
            }
            let outbound = WebRTCVoiceSession(mode: .translation)
            outbound.tag = "out"
            let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                       engineKey: fullEngine, usesContinuousStream: true,
                                       label: "同传模型 · WebRTC UDP")
            attachWarmError(pair)
            let outSess: [String: Any] = [
                "model": "gpt-realtime-translate",
                "audio": [
                    "input": ["transcription": ["model": "gpt-realtime-whisper"], "noise_reduction": ["type": outNR]],
                    "output": ["language": CallLanguage.find(lang).code],
                ],
            ]
            inbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: inSess)
            outbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: outSess)
            return pair

        case "simultaneous_ws":
            let inbound = TranslateStreamSession()
            inbound.tag = "in"
            if useFishOutbound {
                let outbound = makeFishCloneOutbound(language: lang, owner: owner, glossary: glossary,
                                                     outASRPrompt: outASRPrompt, outNR: outNR, vad: vad)
                let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                           engineKey: fullEngine, usesContinuousStream: false,
                                           label: "同传 WS + 我的音色(Fish)")
                attachWarmError(pair)
                inbound.connect(base: settings.trimmedBase, key: settings.apiKey, language: "zh",
                                transcribe: true, noiseReduction: "far_field")
                outbound.connect()
                return pair
            }
            let outbound = TranslateStreamSession()
            outbound.tag = "out"
            let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                       engineKey: fullEngine, usesContinuousStream: true,
                                       label: "同传模型 · WebSocket")
            attachWarmError(pair)
            inbound.connect(base: settings.trimmedBase, key: settings.apiKey, language: "zh",
                            transcribe: true, noiseReduction: "far_field")
            outbound.connect(base: settings.trimmedBase, key: settings.apiKey,
                             language: CallLanguage.find(lang).code,
                             transcribe: true, noiseReduction: outNR)
            return pair

        case "realtime_webrtc":
            let inbound = WebRTCVoiceSession(mode: .realtime)
            inbound.tag = "in"
            let inSess = RealtimeVoiceSession.config(
                model: settings.realtimeModel,
                instructions: Self.inboundPrompt(ownerName: owner, glossary: glossary),
                voice: settings.voice,
                interrupt: false,
                transcribe: true,
                sourceLanguage: customerCode,
                transcriptionPrompt: inASRPrompt,
                noiseReduction: "far_field",
                fastServerVAD: true,
                vadPrefixMs: vad.prefixMs,
                vadSilenceMs: vad.silenceMs,
                forWebRTC: true
            )
            if useFishOutbound {
                let outbound = makeFishCloneOutbound(language: lang, owner: owner, glossary: glossary,
                                                     outASRPrompt: outASRPrompt, outNR: outNR, vad: vad)
                let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                           engineKey: fullEngine, usesContinuousStream: false,
                                           label: "ChatGPT + 我的音色(Fish)")
                attachWarmError(pair)
                inbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: inSess)
                outbound.connect()
                return pair
            }
            let outbound = WebRTCVoiceSession(mode: .realtime)
            outbound.tag = "out"
            let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                       engineKey: fullEngine, usesContinuousStream: false,
                                       label: "ChatGPT \(settings.realtimeModel) · WebRTC")
            attachWarmError(pair)
            let outSess = RealtimeVoiceSession.config(
                model: settings.realtimeModel,
                instructions: Self.outboundPrompt(ownerName: owner, language: lang, glossary: glossary),
                voice: settings.voice,
                interrupt: false,
                transcribe: true,
                sourceLanguage: "zh",
                transcriptionPrompt: outASRPrompt,
                noiseReduction: outNR,
                fastServerVAD: true,
                vadPrefixMs: vad.prefixMs,
                vadSilenceMs: vad.silenceMs,
                forWebRTC: true
            )
            inbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: inSess)
            outbound.connect(base: settings.trimmedBase, key: settings.apiKey, session: outSess)
            return pair

        default:
            // realtime_ws or gemini
            let inbound = Self.makeSession()
            inbound.tag = "in"
            if !settings.usesGemini && useFishOutbound {
                let outbound = makeFishCloneOutbound(language: lang, owner: owner, glossary: glossary,
                                                     outASRPrompt: outASRPrompt, outNR: outNR, vad: vad)
                let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                           engineKey: fullEngine, usesContinuousStream: false,
                                           label: "ChatGPT WS + 我的音色(Fish)")
                attachWarmError(pair)
                Self.connect(inbound, instructions: Self.inboundPrompt(ownerName: owner, glossary: glossary), interrupt: false,
                             sourceLanguage: customerCode, transcriptionPrompt: inASRPrompt,
                             noiseReduction: "far_field", fastServerVAD: true,
                             vadPrefixMs: vad.prefixMs, vadSilenceMs: vad.silenceMs)
                outbound.connect()
                return pair
            }
            let outbound = Self.makeSession()
            outbound.tag = "out"
            let lbl = settings.usesGemini ? "Gemini Live" : "ChatGPT 真人声 · WebSocket"
            let pair = InterpreterPair(inbound: inbound, outbound: outbound, language: lang, callID: callID,
                                       engineKey: fullEngine, usesContinuousStream: false, label: lbl)
            attachWarmError(pair)
            Self.connect(inbound, instructions: Self.inboundPrompt(ownerName: owner, glossary: glossary), interrupt: false,
                         sourceLanguage: customerCode, transcriptionPrompt: inASRPrompt,
                         noiseReduction: "far_field", fastServerVAD: true,
                         vadPrefixMs: vad.prefixMs, vadSilenceMs: vad.silenceMs)
            Self.connect(outbound, instructions: Self.outboundPrompt(ownerName: owner, language: lang, glossary: glossary), interrupt: false,
                         sourceLanguage: "zh", transcriptionPrompt: outASRPrompt,
                         noiseReduction: outNR, fastServerVAD: true,
                         vadPrefixMs: vad.prefixMs, vadSilenceMs: vad.silenceMs)
            return pair
        }
    }

    private func attachWarmError(_ pair: InterpreterPair) {
        for s in [pair.inbound, pair.outbound] {
            s.onError = { [weak pair] e in
                AICallLog.write("warm interpreter error: \(e)")
                Task { @MainActor in pair?.broken = true }
            }
        }
    }

    func prewarmInterpreter(callID: String, number: String?, preferredLanguage: CallLanguage? = nil) {
        guard settings.isConfigured, mode == .off, prewarmed == nil, pendingGoal == nil,
              warmInterpreter?.callID != callID, !endedCalls.contains(callID) else { return }
        warmInterpreter?.close()
        let lang = preferredLanguage ?? CallLanguage.preferred(for: number)
        warmInterpreter = makeInterpreter(language: lang.id, callID: callID)
        AICallLog.write("timing: prewarming interpreter (\(lang.id), engine=\(desiredEngineKey()))")
        prewarmNetworkAndGreeting(callID: callID, language: lang)
    }

    private func dropWarmInterpreter() {
        warmInterpreter?.close()
        warmInterpreter = nil
        prewarmGreetingTask?.cancel()
        prewarmGreetingTask = nil
        prewarmedGreeting = nil
    }

    /// Runs while the phone is still ringing:
    /// 1. Warms the MT HTTP/2 TLS connection pool (`GET /v1/models`, zero token cost) so turn #1
    ///    skips the ~1.5-2.0 s cold DNS+TCP+TLS handshake penalty.
    /// 2. Pre-synthesizes a crisp pickup greeting ("Hello!" etc.) in the user's exact outbound voice
    ///    so the instant UAC connects, the customer hears your voice with 0 ms AI latency!
    private func prewarmNetworkAndGreeting(callID: String, language: CallLanguage) {
        prewarmGreetingTask?.cancel()
        prewarmedGreeting = nil
        guard !settings.usesGemini else { return }

        let openAIBase = settings.trimmedBase
        let openAIKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let openAIVoice = settings.voice
        let customMTBase = settings.cascadeMTBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let customMTKey = settings.cascadeMTKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let mtBaseRaw = customMTBase.isEmpty ? openAIBase : customMTBase
        var mtBase = mtBaseRaw
        while mtBase.hasSuffix("/") { mtBase.removeLast() }
        if mtBase.hasSuffix("/v1") { mtBase.removeLast(3) }
        let mtKey = customMTKey.isEmpty ? openAIKey : customMTKey

        let wantGreeting = settings.autoPickupGreeting
        let greetingText = language.resolvedPickupGreeting(custom: settings.pickupGreetingText)
        let useFish = settings.isFishVoiceCloneReady
        let fishKey = settings.fishKey
        let fishModel = settings.fishModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "s2.1-pro" : settings.fishModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let fishVoiceID = settings.fishVoiceID
        let fishSpeed = settings.fishSpeechSpeed
        let fishClarityEQ = settings.fishTelephoneClarity
        let langID = language.id

        prewarmGreetingTask = Task { [weak self] in
            // 1. Warm the MT HTTPS/HTTP2 socket in the background (free GET /v1/models).
            if !mtKey.isEmpty, let warmURL = URL(string: "\(mtBase)/v1/models") {
                Task.detached(priority: .utility) {
                    var req = URLRequest(url: warmURL)
                    req.timeoutInterval = 4
                    req.setValue("Bearer \(mtKey)", forHTTPHeaderField: "Authorization")
                    _ = try? await URLSession.shared.data(for: req)
                }
            }
            guard wantGreeting, !Task.isCancelled else { return }

            let t0 = Date()
            var pcm24: Data?
            var usedClone = false
            var fishFallbackModel: String?
            var fishFallbackNotice: String?

            if useFish {
                do {
                    let res = try await FishAudioService.synthesizePCM24kWithFallback(
                        key: fishKey,
                        model: fishModel,
                        voiceID: fishVoiceID,
                        text: greetingText,
                        speed: fishSpeed
                    )
                    pcm24 = fishClarityEQ ? TelephoneVoiceClarityFilter().process(res.pcm24k) : res.pcm24k
                    usedClone = true
                    if res.fellBackToFree {
                        fishFallbackModel = res.effectiveModel
                        fishFallbackNotice = "Fish Audio（\(fishModel)）余额不足，本通电话已自动切到免费版 \(res.effectiveModel) 继续用你的音色发声（如需正式版请到 fish.audio 充值按量余额）"
                    }
                } catch {
                    AICallLog.write("prewarm greeting fish failed: \(error.localizedDescription)")
                }
            }
            if pcm24 == nil, !openAIKey.isEmpty, let url = URL(string: "\(openAIBase)/v1/audio/speech") {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 12
                req.setValue("Bearer \(openAIKey)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: [
                    "model": "gpt-4o-mini-tts",
                    "voice": openAIVoice,
                    "input": greetingText,
                    "response_format": "pcm",
                    "instructions": "Say this brief phone pickup greeting warmly, naturally, and briskly like a real person whose call just connected.",
                ])
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   data.count >= 64 {
                    pcm24 = data
                    usedClone = false
                }
            }
            guard !Task.isCancelled, let pcm24, pcm24.count >= 64 else { return }
            let pcm8k = PhoneDecimator().process(pcm24)
            guard !pcm8k.isEmpty else { return }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            AICallLog.write("timing: prewarmed pickup greeting (\"\(greetingText)\", \(pcm8k.count) B, +\(ms) ms, clone=\(usedClone), fishFallback=\(fishFallbackModel ?? "none"))")

            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                let built = PrewarmedGreeting(
                    callID: callID,
                    languageID: langID,
                    text: greetingText,
                    pcm8k: pcm8k,
                    usedClonedVoice: usedClone,
                    fishFallbackModel: fishFallbackModel,
                    fishFallbackNotice: fishFallbackNotice
                )
                self.prewarmedGreeting = built
                if let fb = fishFallbackModel {
                    (self.warmInterpreter?.outbound as? FastCascadeSession)?.setFishModelOverride(fb)
                    (self.outboundSession as? FastCascadeSession)?.setFishModelOverride(fb)
                }
            }
        }
    }

    /// Generates a gentle ~100 ms two-tone chime (24 kHz mono PCM16) played ONLY on
    /// the user's Mac speaker the instant call audio & AI go live, so you immediately
    /// know the customer has picked up and you can start speaking.
    static func makeReadyChimePCM24k() -> Data {
        let sr = 24_000.0
        let totalSamples = Int(sr * 0.11) // 110 ms
        let split = totalSamples / 2
        var samples = [Int16](repeating: 0, count: totalSamples)
        for i in 0 ..< totalSamples {
            let freq = i < split ? 880.0 : 1_318.51 // A5 -> E6 gentle pleasant fifth
            let localIdx = i < split ? i : (i - split)
            let localLen = i < split ? split : (totalSamples - split)
            let env = sin(.pi * Double(localIdx) / Double(max(1, localLen)))
            let amp = 0.08 * env
            let v = sin(2.0 * .pi * freq * Double(i) / sr) * amp
            samples[i] = Int16(max(-32_767, min(32_767, v * 32_767.0))).littleEndian
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    func startTranslate(callID: String, number: String?, audio: VoiceAudioService) {
        guard prepare(callID: callID, number: number, audio: audio) else { return }
        if language.id == "Mandarin Chinese" { language = CallLanguage.preferred(for: number) }
        let lang = language.id
        CallLanguageMemory.remember(language, for: number)
        headsetFlag.value = settings.headsetMode
        customerDigestVoiceFlag.value = settings.customerDigestVoiceMode && settings.hasOpenAIKey
        audio.setCallerMonitorVolume(Float(settings.callerMonitorVolume))

        let wantEngine = desiredEngineKey()
        AICallLog.write("=== START TRANSLATE call=\(callID) lang=\(lang) engine=\(wantEngine) voice=\(settings.voice) headset=\(settings.headsetMode) ===")

        let pair: InterpreterPair
        if let warm = warmInterpreter, warm.callID == callID, !warm.broken, warm.engineKey == wantEngine {
            pair = warm
            AICallLog.write("timing: using prewarmed interpreter (\(warm.engineKey))")
            if warm.language != lang {
                warm.retarget(lang, ownerName: settings.ownerName, glossary: settings.glossary, autoLanguage: autoLanguage)
            }
            warm.setHeadsetMode(settings.headsetMode)
        } else {
            warmInterpreter?.close()
            pair = makeInterpreter(language: lang, callID: callID)
        }
        warmInterpreter = nil
        let inbound = pair.inbound
        let outbound = pair.outbound
        let continuous = pair.usesContinuousStream
        let engineKey = pair.engineKey
        activeEngineBadge = pair.label

        let gate = SpeakerGate()
        let headset = headsetFlag
        let digestVoice = customerDigestVoiceFlag

        inbound.onAudio = { [weak audio] pcm in
            if !digestVoice.value { audio?.playAssistant(pcm) }
        }
        inbound.onSpeechStarted = { [weak self] in Task { @MainActor in
            self?.anySpeechObserved = true
            self?.setPhase("客户正在说…")
            self?.noteCustomerSpeechStarted()
        } }
        inbound.onSpeechStopped = { [weak self] in Task { @MainActor in
            self?.noteCustomerSpeechStopped()
        } }
        inbound.onHeardDelta = { [weak self] d in Task { @MainActor in
            self?.touchCustomerSpeechWatchdog()
            self?.draft("in.heard", .them, d)
        } }
        inbound.onSaidDelta = { [weak self] d in Task { @MainActor in
            self?.touchCustomerSpeechWatchdog()
            self?.setPhase(self?.settings.customerDigestVoiceMode == true ? "客户说话中 · 停嘴后汇总念给你…" : "正在翻成中文给你听…")
            self?.draft("in.said", .them, chinese: true, d)
        } }
        inbound.onHeard = { [weak self] t in Task { @MainActor in
            if let id = self?.settle("in.heard", .them, t) {
                self?.noteCustomerTurnBubble(id)
            }
            self?.noticeLanguage(of: t)
        } }
        inbound.onSaid = { [weak self, weak outbound] t in Task { @MainActor in
            if let id = self?.settle("in.said", .them, chinese: true, t) {
                self?.noteCustomerTurnBubble(id)
            }
            self?.setPhase("待命 · 直接对话")
            if t.count >= 2 {
                outbound?.addContextNote("[Context only] The caller just said (Chinese meaning): \(t)")
            }
        } }
        inbound.onTurnSkipped = { [weak self] in Task { @MainActor in
            self?.discardPendingTranslation(inbound: true)
        } }

        let outDecimator = PhoneDecimator()
        let outClarityFilter: TelephoneVoiceClarityFilter? = (settings.isFishVoiceCloneReady && settings.fishTelephoneClarity)
            ? TelephoneVoiceClarityFilter() : nil
        outbound.onAudio = { [weak audio] pcm in
            let shaped = outClarityFilter?.process(pcm) ?? pcm
            audio?.sendAssistantSpeech(outDecimator.process(shaped))
        }
        outbound.onSpeechStarted = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.anySpeechObserved = true
                self.setPhase(self.holdingLongSentence ? "长句收音中 · 松手或再点即理顺并翻" : "你在说…")
                self.noteUserStartedReplying()
            }
        }
        outbound.onSpeechStopped = { [weak self] in
            Task { @MainActor in if !continuous { self?.setPhase("正在翻成\(lang == "English" ? "英语" : CallLanguage.find(lang).name)给客户…") } }
        }
        outbound.onHeardDelta = { [weak self] d in Task { @MainActor in self?.draft("out.heard", .me, d) } }
        outbound.onSaidDelta = { [weak self] d in Task { @MainActor in
            self?.setPhase("正在用真人声说给客户听…")
            self?.draft("out.said", .me, outboundTranslation: true, d)
        } }
        outbound.onHeard = { [weak self] t in Task { @MainActor in self?.settle("out.heard", .me, t) } }
        outbound.onSaid = { [weak self, weak inbound] t in
            Task { @MainActor in
                self?.settle("out.said", .me, outboundTranslation: true, t)
                self?.setPhase("待命 · 直接对话")
                if t.count >= 2 {
                    inbound?.addContextNote("[Context only] Your client just told the caller: \(t)")
                }
            }
        }
        outbound.onTurnSkipped = { [weak self] in Task { @MainActor in
            self?.discardPendingTranslation(inbound: false)
        } }
        for s in [inbound, outbound] {
            s.onError = { [weak self] e in Task { @MainActor in
                self?.handleEngineError(e, failedEngine: engineKey)
            } }
            if let cascade = s as? FastCascadeSession {
                cascade.onWarning = { [weak self] msg in Task { @MainActor in
                    self?.add(.note, msg)
                } }
            }
        }

        // Caller (8 kHz cellular) -> inbound
        audio.onRemoteAudio = { [weak inbound] pcm in inbound?.appendAudio8k(pcm) }
        // User's Mac mic (wideband 24 kHz!) -> outbound
        let micSpeechLogged = AtomicBool(false)
        let sendSilenceDuringGate = continuous || engineKey.contains("webrtc")
            || engineKey.hasPrefix("cascade") || engineKey.contains("+fishclone")
        audio.onLocalAudio = nil
        audio.onLocalAudio24k = { [weak outbound, weak audio] pcm24 in
            if !headset.value {
                if audio?.isAssistantSounding == true { gate.hold() }
                if gate.isSpeaking {
                    if sendSilenceDuringGate {
                        outbound?.appendAudio24k(Data(count: pcm24.count))
                    }
                    return
                }
            }
            if !micSpeechLogged.value {
                let r = PCM.rms16(pcm24)
                if r >= 0.015 {
                    micSpeechLogged.value = true
                    AICallLog.write(String(format: "out mic: first voice forwarded rms=%.4f", r))
                }
            }
            outbound?.appendAudio24k(pcm24)
        }
        audio.onAssistantBacklogDropped = { [weak self] in Task { @MainActor in
            self?.add(.note, "对方说得太长，中文语音落后太多，跳过了一段；请看聊天记录")
        } }

        sessions = [inbound, outbound]
        outboundSession = outbound
        directMicPassthrough = false
        audio.setDirectMicPassthrough(false)
        audio.setAIRouting(.translate)
        mode = .translate
        usedModes.insert(pair.label)
        interpreterPair = pair
        updateTranslateStatus()
        setPhase("已接通 · 请直接说话")

        // Apply any Fish 402 -> free fallback already detected during ringing so turn #1
        // skips a redundant 402 round-trip.
        if let pre = prewarmedGreeting, pre.callID == callID, let fb = pre.fishFallbackModel {
            (outbound as? FastCascadeSession)?.setFishModelOverride(fb)
            if let notice = pre.fishFallbackNotice {
                add(.note, notice)
            }
        }

        // First activation for this call: play subtle local ready chime AND immediately
        // push the pre-synthesized pickup greeting onto the phone line (0 ms AI wait!).
        if !greetedCallIDs.contains(callID) {
            if greetedCallIDs.count >= 200 { greetedCallIDs.removeAll() }
            greetedCallIDs.insert(callID)
            anySpeechObserved = false
            audio.playAssistant(Self.makeReadyChimePCM24k())
            if settings.autoPickupGreeting && !settings.usesGemini {
                deliverPickupGreetingIfReady(callID: callID, langID: lang, audio: audio, inbound: inbound)
            }
        }
    }

    private func deliverPickupGreetingIfReady(
        callID: String,
        langID: String,
        audio: VoiceAudioService,
        inbound: any VoiceAISession
    ) {
        if let g = prewarmedGreeting, g.callID == callID, g.languageID == langID {
            prewarmedGreeting = nil
            audio.sendAssistantSpeech(g.pcm8k)
            let voiceTag = g.usedClonedVoice ? "用你的声音" : ""
            add(.note, "已接通 · 已自动\(voiceTag)向对方打招呼「\(g.text)」，请直接开口说")
            inbound.addContextNote("[Context only] Your client just greeted the caller: \(g.text)")
            AICallLog.write("timing: instant pickup greeting sent (\"\(g.text)\", 0 ms wait)")
            return
        }
        // Super-fast pickup while greeting synthesis is still finishing: wait up to 1.2 s
        // and only send if neither party has started speaking yet.
        guard let task = prewarmGreetingTask else { return }
        Task { [weak self, weak audio, weak inbound] in
            let deadline = Date().addingTimeInterval(1.2)
            while Date() < deadline {
                if let self, let g = self.prewarmedGreeting, g.callID == callID, g.languageID == langID {
                    guard self.mode == .translate, self.callID == callID, !self.anySpeechObserved,
                          let audio, let inbound else { return }
                    self.prewarmedGreeting = nil
                    if let fb = g.fishFallbackModel {
                        (self.outboundSession as? FastCascadeSession)?.setFishModelOverride(fb)
                        if let notice = g.fishFallbackNotice { self.add(.note, notice) }
                    }
                    audio.sendAssistantSpeech(g.pcm8k)
                    let voiceTag = g.usedClonedVoice ? "用你的声音" : ""
                    self.add(.note, "已接通 · 已自动\(voiceTag)向对方打招呼「\(g.text)」，请直接开口说")
                    inbound.addContextNote("[Context only] Your client just greeted the caller: \(g.text)")
                    AICallLog.write("timing: pickup greeting sent right after synthesis finished (\"\(g.text)\")")
                    return
                }
                if task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    /// Graceful automatic downgrade: WebRTC UDP fails -> WebSocket; simultaneous fails -> Realtime.
    private func handleEngineError(_ message: String, failedEngine: String) {
        guard mode == .translate, let callID, let audio else { return }
        AICallLog.write("engine \(failedEngine) failed: \(message)")
        let baseEngine = failedEngine.replacingOccurrences(of: "+fishclone", with: "")
        if (baseEngine.hasSuffix("_webrtc") || failedEngine.contains("_webrtc")) && !webrtcUnavailable {
            webrtcUnavailable = true
            stopSessions()
            add(.note, "WebRTC UDP 通道连不上（\(message)），已自动切到 WebSocket 继续")
            startTranslate(callID: callID, number: callNumber, audio: audio)
            return
        }
        if baseEngine.hasPrefix("simultaneous") && !simultaneousUnavailable {
            simultaneousUnavailable = true
            stopSessions()
            add(.note, "同传模型不可用（\(message)），已自动切到 ChatGPT 真人声模式")
            startTranslate(callID: callID, number: callNumber, audio: audio)
            return
        }
        fail(message)
    }

    func setHeadsetMode(_ enabled: Bool) {
        settings.headsetMode = enabled
        headsetFlag.value = enabled
        interpreterPair?.setHeadsetMode(enabled)
        if mode == .translate {
            add(.note, enabled ? "已切到耳机模式：边听边说不闭麦（近场降噪）" : "已切到外放模式：播中文时防回声（远场降噪）")
        }
    }

    func setCallerMonitorVolume(_ value: Double) {
        settings.callerMonitorVolume = value
        audio?.setCallerMonitorVolume(Float(value))
    }

    func setDirectMicPassthrough(_ enabled: Bool) {
        guard mode == .translate else { return }
        directMicPassthrough = enabled
        audio?.setDirectMicPassthrough(enabled)
        if enabled {
            setPhase("原声直说中 · 你的声音直接发给对方")
        } else {
            setPhase("待命 · 直接对话")
        }
    }

    func clearOutboundQueue() {
        audio?.clearAssistantUplink()
        add(.note, "已跳过待播出的外语队列")
    }

    /// Whether the active outbound engine actually supports long-sentence hold
    /// (true for Cascade, Fish Clone outbound, and OpenAI Realtime; false for
    /// continuous simultaneous streaming and Gemini Live).
    var supportsLongSentenceHold: Bool {
        guard mode == .translate, let out = outboundSession else { return false }
        if out is FastCascadeSession || out is RealtimeVoiceSession { return true }
        if out is WebRTCVoiceSession { return !(interpreterPair?.usesContinuousStream ?? true) }
        return false
    }

    /// Doubao-style long-sentence mode: supports BOTH press-and-hold (release to organize
    /// & translate) AND quick click-toggle (hands-free long explanation).
    func setLongSentenceHold(_ active: Bool) {
        guard mode == .translate, supportsLongSentenceHold, holdingLongSentence != active else { return }
        holdingLongSentence = active
        outboundSession?.setLongUtteranceHold(active)
        if active {
            setPhase("长句收音中 · 放心慢慢说，松手或再点即理顺并翻")
        } else {
            setPhase("正在理顺你的意思并翻成\(language.name)…")
        }
    }

    func toggleLongSentenceHold() {
        setLongSentenceHold(!holdingLongSentence)
    }

    /// Toggles whether incoming customer speech plays live phrase-by-phrase OR waits
    /// until the customer finishes speaking and reads out the organized Chinese summary.
    func setCustomerDigestVoiceMode(_ enabled: Bool) {
        settings.customerDigestVoiceMode = enabled
        let activeVoice = enabled && settings.hasOpenAIKey
        customerDigestVoiceFlag.value = activeVoice
        if !enabled {
            customerDigestSpeakTask?.cancel()
            customerDigestSpeakTask = nil
        }
        if mode == .translate {
            if enabled && !settings.hasOpenAIKey {
                add(.note, "未配置 OpenAI Key，无法使用「说完汇总念」语音播报，仍保留文字重点卡片")
            } else {
                add(.note, enabled
                    ? "已切到「客户说完汇总念」：对方讲时只出实时字幕，停嘴后直接念理顺后的中文意思"
                    : "已切回「客户实时边听边翻」：保留停嘴后的中文重点卡片")
            }
        }
    }

    // MARK: Customer Turn-End Auto-Digest ("客户刚说完这段话的意思")

    private var customerSpeakingWatchdog: Task<Void, Never>?

    private func armCustomerSpeechWatchdog() {
        customerSpeakingWatchdog?.cancel()
        customerSpeakingWatchdog = Task { [weak self] in
            // Safety fallback: if an engine drops `onSpeechStopped`, never let
            // `customerTurnSpeaking` stick `true` forever (which would mute voice-digest mode).
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.customerTurnSpeaking else { return }
                AICallLog.write("digest: safety watchdog cleared stuck customerTurnSpeaking")
                self.noteCustomerSpeechStopped()
            }
        }
    }

    private func touchCustomerSpeechWatchdog() {
        if customerTurnSpeaking {
            armCustomerSpeechWatchdog()
        }
    }

    private func noteCustomerSpeechStarted() {
        customerTurnSpeaking = true
        customerTurnTimer?.cancel()
        customerTurnTimer = nil
        armCustomerSpeechWatchdog()
    }

    private func noteCustomerSpeechStopped() {
        customerSpeakingWatchdog?.cancel()
        customerSpeakingWatchdog = nil
        customerTurnSpeaking = false
        if !customerTurnCaptionIDs.isEmpty {
            scheduleCustomerTurnDigest()
        }
    }

    private func noteCustomerTurnBubble(_ id: UUID) {
        if !customerTurnCaptionIDs.contains(id) {
            customerTurnCaptionIDs.append(id)
        }
        scheduleCustomerTurnDigest()
    }

    private func noteUserStartedReplying() {
        customerSpeakingWatchdog?.cancel()
        customerSpeakingWatchdog = nil
        customerTurnTimer?.cancel()
        customerTurnTimer = nil
        customerTurnCaptionIDs.removeAll()
        customerTurnSpeaking = false
    }

    private func scheduleCustomerTurnDigest() {
        guard mode == .translate,
              settings.autoCustomerTurnDigest || customerDigestVoiceFlag.value else { return }
        customerTurnTimer?.cancel()
        let idsSnapshot = customerTurnCaptionIDs
        guard !idsSnapshot.isEmpty else { return }
        customerTurnTimer = Task { [weak self] in
            // Wait ~1.15s of quiet after the customer's last sentence — right when it's your turn to reply.
            try? await Task.sleep(nanoseconds: 1_150_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.mode == .translate, !self.customerTurnSpeaking else { return }
                let ids = self.customerTurnCaptionIDs
                guard !ids.isEmpty else { return }
                self.customerTurnCaptionIDs.removeAll()
                self.runCustomerTurnDigest(ids: ids, force: false)
            }
        }
    }

    /// Manually summarizes the customer's latest continuous block on demand.
    func digestLatestCustomerTurnNow() {
        var ids: [UUID] = []
        for c in captions.reversed() {
            if c.speaker == .them {
                ids.insert(c.id, at: 0)
            } else if c.speaker == .me || c.speaker == .digest {
                if !ids.isEmpty { break }
            }
        }
        guard !ids.isEmpty else { return }
        customerTurnTimer?.cancel()
        customerTurnCaptionIDs.removeAll()
        runCustomerTurnDigest(ids: ids, force: true)
    }

    private func runCustomerTurnDigest(ids: [UUID], force: Bool) {
        let turnBubbles = ids.compactMap { id in captions.first { $0.id == id && $0.speaker == .them } }
        guard !turnBubbles.isEmpty else { return }

        let lines: [String] = turnBubbles.compactMap { c in
            let zh = (c.chinese ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !zh.isEmpty && !raw.isEmpty { return "\(zh)（原文：\(raw)）" }
            if !zh.isEmpty { return zh }
            return raw.isEmpty ? nil : raw
        }
        guard !lines.isEmpty else { return }

        let zhOnly = turnBubbles
            .map { (($0.chinese ?? "").isEmpty ? $0.text : ($0.chinese ?? "")).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let totalChars = zhOnly.reduce(0) { $0 + $1.count }
        let voiceDigestOn = customerDigestVoiceFlag.value

        // Short 1-sentence utterance (e.g. "OK / Thanks"):
        // - In live mode: don't spam a digest card unless user manually clicked "总结这段".
        // - In "customerDigestVoiceMode": speak the clean Chinese directly with zero extra LLM delay!
        let isSubstantive = (turnBubbles.count >= 2 && totalChars >= 14) || totalChars >= 28
        if !force && !isSubstantive {
            if voiceDigestOn, let direct = zhOnly.first, !direct.isEmpty {
                speakChineseToUser(direct)
            }
            return
        }

        // Gather up to 2 recent non-note turns before this block for pronoun context.
        let firstIdx = captions.firstIndex { $0.id == turnBubbles.first?.id } ?? captions.count
        let priorContext = captions.prefix(firstIdx)
            .filter { $0.speaker == .me || $0.speaker == .them }
            .suffix(2)
            .map { c -> String in
                if c.speaker == .me {
                    return "我刚才说：\(c.text)" + ((c.translation ?? "").isEmpty ? "" : "（\(c.translation!)）")
                }
                return "客户之前说：\((c.chinese ?? "").isEmpty ? c.text : c.chinese!)"
            }
            .joined(separator: "\n")

        let currentCallID = callID
        let turnCount = turnBubbles.count
        let promptBlock = lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let contextHeader = priorContext.isEmpty ? "" : "【前两句背景】\n\(priorContext)\n\n"
        let prompt = """
        你是一位坐在一旁的中文商务同传助理。客户刚刚一口气说完下面这段话，现在轮到用户接话。
        请用最直白、精炼的简体中文，把客户刚才连着说的这些碎片整理成一眼看懂的核心意思，输出严格 JSON（不要多余解释）：
        {
          "meaning": "1-2句大白话，说清客户这段话真正想表达的意思（保留全部数字、金额、数量、日期、人名，去掉寒暄和绕弯子）",
          "action_needed": "如果客户在问问题、提要求或等你拍板，用一句话写清他现在在等你回答什么；如果只是陈述无需回答则填 null"
        }
        注意：如果语音听写有明显同音错字，请结合原文和上下文还原真实意思。

        \(contextHeader)【客户刚才连着说的内容】
        \(promptBlock)
        """

        customerDigestTask?.cancel()
        isDigestingCustomerTurn = true
        customerDigestTask = Task { [weak self] in
            let reply = try? await Self.chatFast(prompt)
            await MainActor.run {
                guard let self else { return }
                self.isDigestingCustomerTurn = false
                guard self.callID == currentCallID,
                      let reply,
                      let digest = CustomerTurnDigest.parse(from: reply, turnCount: turnCount) else {
                    // If voice-digest mode was on and LLM failed, still read out the Chinese fallback.
                    if voiceDigestOn {
                        self.speakChineseToUser(zhOnly.joined(separator: "，"))
                    }
                    return
                }
                self.latestCustomerDigest = digest
                // Also append an inline highlight card in the chat stream so it's visible in context & saved in history.
                var inline = AICaption(speaker: .digest, text: digest.meaning, chinese: digest.actionNeeded)
                inline.timestamp = digest.updatedAt
                self.captions.append(inline)
                if self.captions.count > 300 { self.captions.removeFirst(self.captions.count - 300) }
                if voiceDigestOn {
                    let spoken = digest.actionNeeded.map { "\(digest.meaning)。他在等你回复：\($0)" } ?? digest.meaning
                    self.speakChineseToUser(spoken)
                }
            }
        }
    }

    /// Streams crisp natural Chinese TTS to the user's Mac speaker/headset for the
    /// organized customer turn summary when "说完汇总念" mode is active.
    private func speakChineseToUser(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, settings.hasOpenAIKey,
              let url = URL(string: settings.trimmedBase + "/v1/audio/speech") else { return }
        customerDigestSpeakTask?.cancel()
        let key = settings.apiKey
        let voice = settings.voice
        let audioRef = audio
        customerDigestSpeakTask = Task {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "model": "gpt-4o-mini-tts",
                "voice": voice,
                "input": trimmed,
                "response_format": "pcm",
                "instructions": "Speak naturally, clearly, and slightly briskly in Simplified Mandarin Chinese like a helpful human interpreter whispering the takeaway to your colleague on a live phone call.",
            ])
            let opened = ChunkedHTTPClient.shared.stream(request: req)
            defer { opened.handle.cancel() }
            var statusCode = 0
            var buf = Data()
            buf.reserveCapacity(8_192)
            do {
                for try await event in opened.stream {
                    if Task.isCancelled { return }
                    switch event {
                    case .response(let code):
                        statusCode = code
                        if code != 200 { return }
                    case .data(let chunk):
                        guard statusCode == 200, !chunk.isEmpty else { continue }
                        buf.append(chunk)
                        if buf.count >= 3_840 {
                            let emitCount = buf.count & ~1
                            audioRef?.playAssistant(Data(buf.prefix(emitCount)))
                            buf.removeFirst(emitCount)
                        }
                    }
                }
                if statusCode == 200, buf.count >= 2 {
                    audioRef?.playAssistant(Data(buf.prefix(buf.count & ~1)))
                }
            } catch {}
        }
    }

    private func setPhase(_ text: String) {
        guard mode == .translate, phase != text else { return }
        phase = text
    }

    // MARK: Language selection

    private weak var outboundSession: (any VoiceAISession)?
    private var detecting = false

    private func updateTranslateStatus() {
        let who = autoLanguage && !autoDetectedOnce
            ? "\(language.name)（开头自动识别）"
            : language.name
        status = "\(activeEngineBadge) · 你说中文 → 客户听\(who) · 客户说的话 → 你听中文"
    }

    func setTargetLanguage(_ lang: CallLanguage, auto: Bool = false) {
        if !auto {
            CallLanguageMemory.remember(lang, for: callNumber)
            autoDetectedOnce = true
        }
        if auto && lang == language {
            autoDetectedOnce = true
            return
        }
        language = lang
        if mode == .translate, outboundSession != nil, let pair = interpreterPair {
            pair.retarget(lang.id, ownerName: settings.ownerName, glossary: settings.glossary, autoLanguage: autoLanguage)
            if auto {
                autoDetectedOnce = true
                add(.note, "识别到客户说\(lang.name)，已锁定输出为\(lang.name)（可手动改）")
            } else {
                add(.note, "客户语言已切为\(lang.name)")
            }
            updateTranslateStatus()
        }
    }

    fileprivate func noticeLanguage(of text: String) {
        guard autoLanguage, !autoDetectedOnce, mode == .translate, !detecting else { return }
        if let lang = CallLanguage.byScript(text) {
            if lang.id != "Mandarin Chinese" { setTargetLanguage(lang, auto: true) }
            return
        }
        if looksChinese(text) { return }
        let words = text.split(separator: " ").count
        guard words >= 3 || text.count >= 14 else { return }
        detecting = true
        Task {
            defer { detecting = false }
            let names = CallLanguage.all.map(\.id).joined(separator: ", ")
            guard let answer = try? await Self.chat("Which language is this phone-call sentence in? Answer with exactly one name from this list and nothing else: \(names).\n\n\(text)") else { return }
            let name = answer.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if let lang = CallLanguage.all.first(where: { $0.id.caseInsensitiveCompare(name) == .orderedSame }),
               !lang.id.contains("Chinese") {
                setTargetLanguage(lang, auto: true)
            }
        }
    }

    // MARK: AI Agent (代打 / 接听)

    func startAgent(
        callID: String,
        number: String?,
        goal: String,
        screening: Bool,
        audio: VoiceAudioService,
        speakFirst: Bool,
        lateStart: Bool = false
    ) {
        guard prepare(callID: callID, number: number, audio: audio) else { return }
        self.goal = goal
        activeAgentScreening = screening
        activeAgentSpeakFirst = speakFirst
        dropWarmInterpreter()
        usedModes.insert(screening ? "AI 接听" : "AI 代打")
        let agent: AgentSession
        if let warm = prewarmed, !warm.broken, warm.goal == goal, warm.screening == screening {
            agent = warm
            AICallLog.write("timing: using prewarmed AI session")
        } else {
            prewarmed?.session.close()
            agent = makeAgent(goal: goal, screening: screening, audio: audio)
        }
        prewarmed = nil
        activeAgentSession = agent
        let s = agent.session
        audio.onRemoteAudio = { [weak s] pcm in s?.appendAudio8k(pcm) }
        audio.onLocalAudio = nil
        audio.onLocalAudio24k = nil
        sessions = [s]
        audio.setAIRouting(.agent)
        mode = .agent
        activeEngineBadge = screening ? "AI 接听" : "AI 代打"
        status = screening ? "AI 正在替你接听，问清对方是谁、什么事" : "AI 正在替你通话"
        if speakFirst {
            let kick = screening
                ? "Pick up like a person would: a quick casual hello, say \(agent.ownerText) can't come to the phone, and ask who's calling."
                : lateStart
                    ? "The call connected a few seconds ago and they already said hello. Jump in naturally, in one breath: a quick casual hi, then why you're calling."
                    : "The call just connected and they're silent. Open like a real person would, in one breath: a quick casual hi, then why you're calling."
            let heard = agent.heard
            DispatchQueue.main.asyncAfter(deadline: .now() + (lateStart ? 0.3 : 2.0)) { [weak s] in
                guard let s, !heard.isSpeaking else { return }
                s.requestResponse(kick)
            }
        }
    }

    func prewarmAgent(goal: String, language: CallLanguage, audio: VoiceAudioService) {
        if let existing = prewarmed, existing.broken {
            existing.session.close()
            prewarmed = nil
        }
        guard settings.isConfigured, prewarmed == nil else { return }
        self.language = language
        prewarmed = makeAgent(goal: goal, screening: false, audio: audio)
        AICallLog.write("timing: prewarming AI while ringing")
    }

    func dropPrewarmed() {
        prewarmed?.session.close()
        prewarmed = nil
    }

    var hasPrewarmed: Bool {
        if let warm = prewarmed, !warm.broken { return true }
        return false
    }

    private final class AgentSession {
        let session: any VoiceAISession
        let heard: SpeakerGate
        let goal: String
        let screening: Bool
        let ownerText: String
        let usedWebRTC: Bool
        var broken = false

        init(
            session: any VoiceAISession,
            heard: SpeakerGate,
            goal: String,
            screening: Bool,
            ownerText: String,
            usedWebRTC: Bool
        ) {
            self.session = session
            self.heard = heard
            self.goal = goal
            self.screening = screening
            self.ownerText = ownerText
            self.usedWebRTC = usedWebRTC
        }
    }

    private var prewarmed: AgentSession?
    private var activeAgentSession: AgentSession?
    private var activeAgentScreening = false
    private var activeAgentSpeakFirst = true

    private func handleAgentError(_ message: String, agent: AgentSession) {
        agent.broken = true
        if prewarmed === agent {
            AICallLog.write("warm agent error (discarding broken prewarm): \(message)")
            agent.session.close()
            prewarmed = nil
            if agent.usedWebRTC { webrtcUnavailable = true }
            return
        }
        guard mode == .agent, activeAgentSession === agent, let callID, let audio else { return }
        AICallLog.write("agent error (webrtc=\(agent.usedWebRTC)): \(message)")
        if agent.usedWebRTC && !webrtcUnavailable {
            webrtcUnavailable = true
            stopSessions()
            add(.note, "Agent WebRTC 通道连不上（\(message)），已自动切到 WebSocket 继续")
            startAgent(
                callID: callID,
                number: callNumber,
                goal: agent.goal,
                screening: agent.screening,
                audio: audio,
                speakFirst: activeAgentSpeakFirst && !anySpeechObserved,
                lateStart: true
            )
            return
        }
        fail(message)
    }

    private func makeAgent(goal: String, screening: Bool, audio: VoiceAudioService) -> AgentSession {
        let owner = settings.ownerName.trimmingCharacters(in: .whitespaces)
        let ownerText = owner.isEmpty ? "the owner of this phone" : owner
        let task = screening
            ? """
              Someone is calling \(ownerText), who can't take the call right now. Answer politely \
              as \(ownerText)'s assistant. Find out who is calling, from which company if any, \
              and what it is about, plus any callback number or deadline. Keep it short and \
              friendly; when you have that, say you will pass the message on and say goodbye. \
              Never agree to payments, never share personal details, verification codes or \
              passwords.
              """
            : """
              You are on a phone call on behalf of \(ownerText). Their goal, written in Chinese:
              <<<\(goal)>>>
              Pursue that goal politely and efficiently. Use only facts from the goal; if you are \
              asked for something you don't know, say you will check and get back. Never invent \
              personal details, never agree to pay or sign up beyond the goal. When the goal is \
              done or clearly impossible, thank them and say goodbye.
              """
        let instructions = """
        \(task)

        # Language
        Speak \(language.id) by default. If the other person speaks a different language, switch \
        to theirs and stay there.

        # How you sound
        You are on a real phone call. Sound like a relaxed, friendly person, not a customer-service \
        bot or a voice assistant.
        - Talk casually, with contractions and everyday words. Short sentences. Usually one thought \
        per turn, then stop and let them talk.
        - React before you answer, like people do: "oh, okay", "ah, got it", "mm, right", "oh nice". \
        In Chinese: "嗯", "哦这样啊", "好的好的", "对对". Use them naturally, not every time.
        - Never recap or repeat back everything they said. Never use corporate customer-service phrases.
        - End calls naturally: a quick "okay, thanks, bye!"

        Don't volunteer that you're an AI. If they ask directly, be honest: you're \(ownerText)'s \
        AI assistant, then carry on naturally.
        """
        let useRTC = !settings.usesGemini && settings.useWebRTC && !webrtcUnavailable
        let s: any VoiceAISession = useRTC ? WebRTCVoiceSession(mode: .realtime) : Self.makeSession()
        s.tag = "agent"
        let decimator = PhoneDecimator()
        s.onAudio = { [weak audio] pcm in
            audio?.sendAssistantSpeech(decimator.process(pcm))
            audio?.playAssistant(pcm)
        }
        let heard = SpeakerGate()
        let agent = AgentSession(
            session: s,
            heard: heard,
            goal: goal,
            screening: screening,
            ownerText: ownerText,
            usedWebRTC: useRTC
        )
        s.onSpeechStarted = { [weak audio, weak self] in
            Task { @MainActor in
                self?.anySpeechObserved = true
                self?.closeDraft("ag.said")
            }
            heard.extend(by: 60)
            audio?.clearAssistantUplink()
            audio?.stopAssistantPlayback()
        }
        s.onHeardDelta = { [weak self] d in Task { @MainActor in self?.draft("ag.heard", .them, d) } }
        s.onSaidDelta = { [weak self] d in Task { @MainActor in self?.draft("ag.said", .ai, d) } }
        s.onHeard = { [weak self] t in Task { @MainActor in self?.settle("ag.heard", .them, t, translate: true) } }
        s.onSaid = { [weak self] t in Task { @MainActor in self?.settle("ag.said", .ai, t, translate: true) } }
        s.onError = { [weak self, weak agent] e in
            Task { @MainActor in
                guard let self, let agent else { return }
                self.handleAgentError(e, agent: agent)
            }
        }

        if let rtc = s as? WebRTCVoiceSession {
            let cfg = RealtimeVoiceSession.config(
                model: settings.realtimeModel,
                instructions: instructions,
                voice: settings.voice,
                interrupt: true,
                transcribe: true,
                noiseReduction: "far_field",
                fastServerVAD: false,
                forWebRTC: true
            )
            rtc.connect(base: settings.trimmedBase, key: settings.apiKey, session: cfg)
        } else {
            Self.connect(s, instructions: instructions, interrupt: true, noiseReduction: "far_field")
        }
        return agent
    }

    private func prepare(callID: String, number: String?, audio: VoiceAudioService) -> Bool {
        guard settings.isConfigured else {
            lastError = "先在 设置 › AI 通话助手 里填 API Key"
            return false
        }
        guard audio.isRunning else {
            lastError = "通话声音还没接通，稍等一下再开 AI"
            return false
        }
        stopSessions()
        if self.callID != callID {
            captions = []
            drafts = [:]
            inboundAwaitingChinese = []
            outboundAwaitingTranslation = []
            liveSummary = nil
            summary = nil
            summaryError = nil
            latestCustomerDigest = nil
            isDigestingCustomerTurn = false
            customerTurnCaptionIDs.removeAll()
            customerTurnSpeaking = false
            settledTurnsSinceSummary = 0
            lastSummaryAt = .distantPast
            autoDetectedOnce = false
            usedModes = []
            callStartedAt = Date()
            loadPreviousCall(for: number, excludingID: callID)
        }
        callNumber = number
        self.callID = callID
        self.audio = audio
        lastError = nil
        return true
    }

    static func makeSession() -> any VoiceAISession {
        AICallSettings.shared.usesGemini ? GeminiLiveSession() : RealtimeVoiceSession()
    }

    static func connect(
        _ s: any VoiceAISession,
        instructions: String,
        interrupt: Bool,
        eagerness: String = "high",
        transcribe: Bool = true,
        sourceLanguage: String? = nil,
        transcriptionPrompt: String? = nil,
        noiseReduction: String? = nil,
        fastServerVAD: Bool = false,
        vadPrefixMs: Int = 260,
        vadSilenceMs: Int = 400
    ) {
        let settings = AICallSettings.shared
        if let g = s as? GeminiLiveSession {
            g.connect(key: settings.geminiKey, model: settings.geminiModel, voice: settings.geminiVoice,
                      instructions: instructions, interrupt: interrupt, eagerness: eagerness)
        } else if let r = s as? RealtimeVoiceSession {
            r.connect(
                base: settings.trimmedBase,
                model: settings.realtimeModel,
                key: settings.apiKey,
                session: RealtimeVoiceSession.config(
                    instructions: instructions,
                    voice: settings.voice,
                    interrupt: interrupt,
                    transcribe: transcribe,
                    sourceLanguage: sourceLanguage,
                    transcriptionPrompt: transcriptionPrompt,
                    noiseReduction: noiseReduction,
                    fastServerVAD: fastServerVAD,
                    vadPrefixMs: vadPrefixMs,
                    vadSilenceMs: vadSilenceMs,
                    eagerness: eagerness,
                    forWebRTC: false
                )
            )
        }
    }

    // MARK: Stop & Hang-up

    func takeOver() {
        stopSessions()
        add(.note, "你接过了电话")
        saveRecord(summarizing: true, notify: false)
    }

    /// Invoked by `CallCenter` when `maVoAudio.onError` reports a mid-call audio
    /// bridge failure, so AI sessions pause cleanly instead of spinning silently.
    func handleAudioError(_ message: String) {
        dropPrewarmed()
        dropWarmInterpreter()
        if mode != .off {
            fail("通话音频中断：\(message)")
        } else {
            lastError = "通话音频中断：\(message)"
        }
    }

    func callEnded() {
        if endedCalls.count >= 200 { endedCalls.removeAll() }
        if let warm = warmInterpreter { endedCalls.insert(warm.callID) }
        if let callID { endedCalls.insert(callID) }
        previousCallTask?.cancel()
        previousCallTask = nil
        dropPrewarmed()
        dropWarmInterpreter()
        stopSessions()
        saveRecord(summarizing: true, notify: true)
        callID = nil
        pendingGoal = nil
        pendingLanguage = nil
        pendingTranslate = false
        previousCall = nil
    }

    // MARK: Live Rolling Summary & Records

    private var usedModes: Set<String> = []
    private var callStartedAt: Date?
    private var callNumber: String?
    private var endedCalls: Set<String> = []

    private func currentRecordSnapshot() -> AICallRecord? {
        guard let callID, captions.contains(where: { $0.speaker != .note }) else { return nil }
        let secs = callStartedAt.map { max(1, Int(Date().timeIntervalSince($0))) }
        return AICallRecord(
            id: callID,
            date: callStartedAt ?? Date(),
            number: callNumber,
            modes: usedModes.sorted(),
            lines: captions.map {
                .init(
                    who: $0.speaker.label,
                    text: $0.text,
                    chinese: $0.chinese,
                    translation: $0.translation,
                    timestamp: $0.timestamp
                )
            },
            summary: liveSummary?.plainText ?? summary,
            durationSeconds: secs,
            language: language.name,
            structuredSummary: liveSummary
        )
    }

    private func saveRecord(summarizing: Bool, notify: Bool) {
        guard let record = currentRecordSnapshot() else { return }
        AICallHistory.save(record)
        guard summarizing else { return }
        let spokenCount = record.lines.filter { $0.who != "提示" }.count
        guard spokenCount >= 1 else { return }
        runFinalSummary(for: record, notify: notify)
    }

    func refreshLiveSummaryNow() {
        guard let record = currentRecordSnapshot() else { return }
        triggerRollingSummary(for: record, force: true)
    }

    private func maybeTriggerRollingSummary() {
        guard settings.autoLiveSummary, mode != .off, !isSummarizing else { return }
        settledTurnsSinceSummary += 1
        let realTurns = captions.filter { $0.speaker != .note }.count
        let elapsed = Date().timeIntervalSince(lastSummaryAt)
        let shouldRun: Bool
        if liveSummary == nil {
            shouldRun = realTurns >= 3 && elapsed >= 12
        } else {
            shouldRun = (settledTurnsSinceSummary >= 4 && elapsed >= 20)
                || (settledTurnsSinceSummary >= 2 && elapsed >= 45)
        }
        guard shouldRun, let record = currentRecordSnapshot() else { return }
        triggerRollingSummary(for: record, force: false)
    }

    private func triggerRollingSummary(for record: AICallRecord, force: Bool) {
        if isSummarizing && !force { return }
        summaryTask?.cancel()
        isSummarizing = true
        summaryError = nil
        let existing = liveSummary
        let currentCallID = record.id
        summaryTask = Task { [weak self] in
            let result = await Self.summarizeRecord(record, previousSummary: existing, live: true)
            await MainActor.run {
                guard let self else { return }
                self.isSummarizing = false
                if let result {
                    self.lastSummaryAt = Date()
                    self.settledTurnsSinceSummary = 0
                    if self.callID == currentCallID {
                        self.liveSummary = result
                        self.summary = result.plainText
                        if let snap = self.currentRecordSnapshot() { AICallHistory.save(snap) }
                    }
                } else if force {
                    self.summaryError = "暂时没整理出来，可以稍后再点一次"
                }
            }
        }
    }

    private func runFinalSummary(for record: AICallRecord, notify: Bool) {
        let existing = liveSummary
        let id = record.id
        isSummarizing = true
        Task { [weak self] in
            let result = await Self.summarizeRecord(record, previousSummary: existing, live: false)
            await MainActor.run {
                guard let self else { return }
                self.isSummarizing = false
                guard let result else { return }
                AICallHistory.update(id) {
                    $0.structuredSummary = result
                    $0.summary = result.plainText
                }
                if self.callID == id || self.callID == nil {
                    self.liveSummary = result
                    self.summary = result.plainText
                }
                if notify {
                    SystemNotifications.shared?.post(title: "AI 谈话概要已生成", body: result.notificationBody)
                }
            }
        }
    }

    static func transcriptText(for record: AICallRecord, maxLines: Int = 80) -> String {
        let relevant = record.lines.filter { $0.who != "提示" && $0.who != "客户重点" }.suffix(maxLines)
        return relevant.compactMap { l -> String? in
            switch l.who {
            case "对方":
                if let zh = l.chinese, !zh.isEmpty, zh != l.text {
                    return l.text.isEmpty ? "客户：\(zh)" : "客户：\(zh)（原文：\(l.text)）"
                }
                return l.text.isEmpty ? nil : "客户：\(l.text)"
            case "我":
                let raw = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let tr = (l.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty && !tr.isEmpty { return "我：\(raw)（发给对方的译文：\(tr)）" }
                if !raw.isEmpty { return "我：\(raw)" }
                return tr.isEmpty ? nil : "我（译文）：\(tr)"
            case "AI":
                if let zh = l.chinese, !zh.isEmpty { return "AI替我说：\(zh)" }
                return l.text.isEmpty ? nil : "AI替我说：\(l.text)"
            default:
                return nil
            }
        }.joined(separator: "\n")
    }

    static func summarizeRecord(
        _ record: AICallRecord,
        previousSummary: StructuredCallSummary? = nil,
        live: Bool = false
    ) async -> StructuredCallSummary? {
        let transcript = transcriptText(for: record)
        guard !transcript.isEmpty else { return nil }
        let prevBlock: String
        if let prev = previousSummary, !prev.isEmpty {
            prevBlock = "\n\n【之前已整理的前半段概要（请保留前面仍有效的重要信息，把新对话合并进去，不要丢失前面的数字、人名、价格、时间）】\n\(prev.plainText)\n"
        } else {
            prevBlock = ""
        }
        let stageNote = live
            ? "这通电话【正在进行中】，用户需要扫一眼就知道前面谈了什么、哪些定了、哪些还没定，方便接着往下谈。"
            : "这通电话【已经结束】，请整理成一份完整的中文谈话纪要，方便日后查阅和跟进。"
        let prompt = """
        你是一位极简高效的商务中文秘书。\(stageNote)
        请根据下面的通话内容，输出一个严格的 JSON 对象（不要任何多余解释），字段如下：
        {
          "topic": "一句话主题（25字以内，说清在谈什么事）",
          "highlights": ["前面已经讲过的重要事实/背景/报价/需求（每条15-35字，精确保留所有数字、金额、时间、人名、地点）"],
          "agreed": ["双方已经确定或达成一致的事（没有就留空数组 []）"],
          "open_questions": ["还没定下来、存在分歧、或对方问了还没回答的事（没有就留空数组 []）"],
          "next_steps": ["接下来需要确认或跟进的具体动作（没有就留空数组 []）"]
        }
        要求：
        1. 全部用简体中文，大白话、短句、一眼能扫完，每组最多 5 条。
        2. 只写对话里真实出现过的信息，绝不编造。
        3. 重要数字、金额、日期、人名、公司名必须原样保留。
        4. 语音听写偶尔会出现同音错字（例如把“发货”写成“花卉”），请结合括号里的译文和上下文还原真实意思，不要照抄明显错别字。\(prevBlock)

        【对话记录】
        \(transcript)
        """
        guard let reply = try? await chat(prompt) else { return nil }
        return StructuredCallSummary.parse(from: reply, updatedAt: Date())
    }

    private func stopSessions() {
        sessions.forEach { $0.close() }
        sessions = []
        interpreterPair = nil
        outboundSession = nil
        activeAgentSession = nil
        audio?.onRemoteAudio = nil
        audio?.onLocalAudio = nil
        audio?.onLocalAudio24k = nil
        audio?.onAssistantBacklogDropped = nil
        audio?.setDirectMicPassthrough(false)
        directMicPassthrough = false
        holdingLongSentence = false
        customerSpeakingWatchdog?.cancel()
        customerSpeakingWatchdog = nil
        customerTurnTimer?.cancel()
        customerTurnTimer = nil
        customerDigestTask?.cancel()
        customerDigestTask = nil
        customerDigestSpeakTask?.cancel()
        customerDigestSpeakTask = nil
        customerTurnCaptionIDs.removeAll()
        customerTurnSpeaking = false
        isDigestingCustomerTurn = false
        for key in Array(drafts.keys) { closeDraft(key) }
        inboundAwaitingChinese.removeAll()
        outboundAwaitingTranslation.removeAll()
        phase = ""
        activeEngineBadge = ""
        audio?.setAIRouting(.off)
        if mode != .off { mode = .off }
        status = ""
    }

    private func fail(_ message: String) {
        guard mode != .off else { return }
        lastError = message
        stopSessions()
        add(.note, "AI 已停止，电话交回给你：\(message)")
    }

    // MARK: Captions (strict FIFO pairing — late translations NEVER jump to next turn!)

    private var drafts: [String: UUID] = [:]

    private func index(of id: UUID?) -> Int? {
        guard let id else { return nil }
        return captions.lastIndex { $0.id == id }
    }

    /// Removes the oldest pending turn ID when an MT/translation turn fails or produces
    /// empty text, preventing an off-by-one permanent desync on subsequent bubbles.
    private func discardPendingTranslation(inbound: Bool) {
        if inbound {
            closeDraft("in.said")
            if !inboundAwaitingChinese.isEmpty {
                inboundAwaitingChinese.removeFirst()
            }
        } else {
            closeDraft("out.said")
            if !outboundAwaitingTranslation.isEmpty {
                outboundAwaitingTranslation.removeFirst()
            }
        }
    }

    /// Finds the most recent empty-text bubble for `speaker`, skipping intervening
    /// `.note`/`.digest`/other-speaker bubbles so out-of-order `onSaid` -> `onHeard`
    /// still pairs accurately without stealing an older completed turn.
    private func recentEmptyTextIndex(for speaker: AICaption.Speaker) -> Int? {
        var inspected = 0
        for idx in stride(from: captions.count - 1, through: 0, by: -1) {
            let c = captions[idx]
            if c.speaker == .note || c.speaker == .digest { continue }
            inspected += 1
            if inspected > 6 { break }
            if c.speaker == speaker {
                return c.text.isEmpty ? idx : nil
            }
        }
        return nil
    }

    private static func joinDelta(_ existing: String, _ delta: String) -> String {
        guard !existing.isEmpty, !delta.isEmpty,
              let last = existing.unicodeScalars.last,
              let first = delta.unicodeScalars.first else {
            return existing + delta
        }
        // Only insert a space after terminal ASCII punctuation followed by an ASCII
        // alphanumeric (never between two alphanumerics, which would split English BPE
        // subwords like "Hel"+"lo" -> "Hel lo" or numbers like "1"+"500" -> "1 500").
        let isASCIIPunctTail = last.isASCII && ".!?,;:".unicodeScalars.contains(last)
        let isASCIIHead = first.isASCII && CharacterSet.alphanumerics.contains(first)
        if isASCIIPunctTail && isASCIIHead && !(last == "." && CharacterSet.decimalDigits.contains(first)) {
            return existing + " " + delta
        }
        return existing + delta
    }

    private func draft(
        _ key: String,
        _ speaker: AICaption.Speaker,
        chinese: Bool = false,
        outboundTranslation: Bool = false,
        _ delta: String
    ) {
        guard mode != .off else { return }
        if let i = index(of: drafts[key]) {
            if chinese {
                captions[i].chinese = Self.joinDelta(captions[i].chinese ?? "", delta)
            } else if outboundTranslation {
                captions[i].translation = Self.joinDelta(captions[i].translation ?? "", delta)
            } else {
                captions[i].text = Self.joinDelta(captions[i].text, delta)
            }
            return
        }

        // Strict FIFO pairing: attach translation to the OLDEST awaiting bubble of this speaker.
        let target: Int
        if chinese, let id = inboundAwaitingChinese.first, let i = index(of: id) {
            target = i
            captions[i].chinese = Self.joinDelta(captions[i].chinese ?? "", delta)
        } else if outboundTranslation, let id = outboundAwaitingTranslation.first, let i = index(of: id) {
            target = i
            captions[i].translation = Self.joinDelta(captions[i].translation ?? "", delta)
        } else if !chinese && !outboundTranslation,
                  let i = recentEmptyTextIndex(for: speaker) {
            target = i
            captions[i].text = Self.joinDelta(captions[i].text, delta)
        } else {
            let item: AICaption
            if chinese {
                item = AICaption(speaker: speaker, text: "", chinese: delta)
            } else if outboundTranslation {
                item = AICaption(speaker: speaker, text: "", translation: delta)
            } else {
                item = AICaption(speaker: speaker, text: delta)
            }
            captions.append(item)
            if captions.count > 300 { captions.removeFirst(captions.count - 300) }
            target = captions.count - 1
            if !chinese && !outboundTranslation {
                if speaker == .them { inboundAwaitingChinese.append(item.id) }
                if speaker == .me { outboundAwaitingTranslation.append(item.id) }
            }
        }
        captions[target].live = true
        drafts[key] = captions[target].id
    }

    @discardableResult
    private func settle(
        _ key: String,
        _ speaker: AICaption.Speaker,
        chinese: Bool = false,
        outboundTranslation: Bool = false,
        _ text: String,
        translate: Bool = false
    ) -> UUID? {
        let resolvedID: UUID?
        if let draftID = drafts.removeValue(forKey: key) {
            resolvedID = draftID
        } else if chinese {
            resolvedID = inboundAwaitingChinese.first
        } else if outboundTranslation {
            resolvedID = outboundAwaitingTranslation.first
        } else {
            resolvedID = nil
        }

        let affectedID: UUID?
        if let id = resolvedID, let i = index(of: id) {
            affectedID = id
            if chinese {
                captions[i].chinese = text
                inboundAwaitingChinese.removeAll { $0 == id }
            } else if outboundTranslation {
                captions[i].translation = text
                outboundAwaitingTranslation.removeAll { $0 == id }
            } else {
                captions[i].text = text
            }
            captions[i].live = drafts.values.contains(captions[i].id)
            if translate, !chinese, !outboundTranslation, !looksChinese(text) {
                translateCaption(captions[i].id, text)
            }
        } else if chinese {
            let item = AICaption(speaker: speaker, text: "", chinese: text)
            captions.append(item)
            affectedID = item.id
        } else if outboundTranslation {
            let item = AICaption(speaker: speaker, text: "", translation: text)
            captions.append(item)
            affectedID = item.id
        } else {
            // Source speech completed without prior deltas (e.g. Deepgram or fast Realtime)
            if (speaker == .them || speaker == .me), mode == .translate,
               let i = recentEmptyTextIndex(for: speaker) {
                captions[i].text = text
                affectedID = captions[i].id
            } else {
                let item = AICaption(speaker: speaker, text: text)
                captions.append(item)
                affectedID = item.id
                if captions.count > 300 { captions.removeFirst(captions.count - 300) }
                if speaker == .them && mode == .translate { inboundAwaitingChinese.append(item.id) }
                if speaker == .me && mode == .translate { outboundAwaitingTranslation.append(item.id) }
                if translate, !looksChinese(text) { translateCaption(item.id, text) }
            }
        }

        // Prevent stale unmatched IDs from accumulating indefinitely if a turn had no reply
        if inboundAwaitingChinese.count > 6 { inboundAwaitingChinese.removeFirst() }
        if outboundAwaitingTranslation.count > 6 { outboundAwaitingTranslation.removeFirst() }

        if speaker != .note && speaker != .digest, (chinese || key == "out.heard" || key == "ag.heard" || key == "ag.said") {
            maybeTriggerRollingSummary()
        }
        return affectedID
    }

    private func closeDraft(_ key: String) {
        guard let i = index(of: drafts.removeValue(forKey: key)) else { return }
        captions[i].live = drafts.values.contains(captions[i].id)
    }

    private func translateCaption(_ id: UUID, _ text: String) {
        Task {
            if let zh = try? await Self.chat("把下面这句电话里的话翻译成简体中文，只输出译文：\n\(text)") {
                if let i = captions.firstIndex(where: { $0.id == id }) { captions[i].chinese = zh }
            }
        }
    }

    private func add(_ speaker: AICaption.Speaker, _ text: String, translate: Bool = false) {
        captions.append(AICaption(speaker: speaker, text: text))
        if captions.count > 300 { captions.removeFirst(captions.count - 300) }
        guard translate, !looksChinese(text) else { return }
        translateCaption(captions.last!.id, text)
    }

    private func looksChinese(_ s: String) -> Bool {
        let han = s.unicodeScalars.filter { (0x4E00 ... 0x9FFF).contains($0.value) }.count
        return han * 3 >= s.count
    }

    // MARK: Text model helper

    static func chat(_ prompt: String) async throws -> String {
        try await chatWithModel(prompt, preferFast: false)
    }

    /// Ultra-low-latency text call (uses `cascadeMTModel` e.g. `gpt-5.4-nano`)
    /// for instant turn-end customer monologue digests.
    static func chatFast(_ prompt: String) async throws -> String {
        try await chatWithModel(prompt, preferFast: true)
    }

    private static func chatWithModel(_ prompt: String, preferFast: Bool) async throws -> String {
        let settings = AICallSettings.shared
        if settings.usesGemini {
            return try await GeminiLiveSession.generate(
                key: settings.geminiKey,
                model: settings.geminiTextModel,
                prompt: prompt
            )
        }
        let fastBase = settings.cascadeMTBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let fastKey = settings.cascadeMTKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let useCustomFast = preferFast && !fastBase.isEmpty
        var base = useCustomFast ? fastBase : settings.trimmedBase
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1") { base.removeLast(3) }
        let key = (useCustomFast && !fastKey.isEmpty) ? fastKey : settings.apiKey
        let fastModel = settings.cascadeMTModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (preferFast && !fastModel.isEmpty) ? fastModel : settings.textModel
        guard let url = URL(string: base + "/v1/chat/completions") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = preferFast ? 15 : 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [["role": "user", "content": prompt]],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw URLError(.badServerResponse)
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Connection check

    static func realtimeVoiceCheck() async -> String {
        let s = AICallSettings.shared
        let session = makeSession()
        let modelName = s.usesGemini ? s.geminiModel : s.realtimeModel
        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let lock = NSLock()
            var done = false
            var bytes = 0
            func finish(_ text: String) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true
                session.close()
                cont.resume(returning: text)
            }
            session.onAudio = { pcm in
                lock.lock(); bytes += pcm.count; let enough = bytes >= 24_000; lock.unlock()
                if enough { finish("WebSocket 实时语音正常可用") }
            }
            session.onSaid = { _ in
                lock.lock(); let got = bytes; lock.unlock()
                finish(got > 0 ? "WebSocket 实时语音正常可用" : "实时语音连上了，但没收到声音")
            }
            session.onError = { e in finish("Key 正常，但实时语音不行：\(e)") }
            connect(session, instructions: "Reply with one short word.", interrupt: true, transcribe: false)
            session.requestResponse("Say: hello.")
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                finish("实时语音 20 秒没回应（网络慢或模型 \(modelName) 不可用）")
            }
        }
    }

    static func testConnection() async -> String {
        let s = AICallSettings.shared
        if s.usesGemini {
            guard s.isConfigured,
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(s.geminiModel)") else {
                return "还没填 Gemini API Key"
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(s.geminiKey, forHTTPHeaderField: "x-goog-api-key")
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
                case 200: return await realtimeVoiceCheck()
                case 400, 401, 403: return "Gemini API Key 不对或没开通"
                case 404: return "找不到模型 \(s.geminiModel)"
                case let code: return "Gemini 返回 \(code)"
                }
            } catch {
                return "连不上 Gemini：\(error.localizedDescription)（在国内需要代理）"
            }
        }
        guard s.isConfigured else { return "还没填 API Key" }

        if s.translateEngine == "cascade" {
            let hasSoniox = !s.sonioxKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasDeepgram = !s.deepgramKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let usingSoniox = (s.cascadeSTTProvider == "soniox" && hasSoniox)
                || (s.cascadeSTTProvider != "deepgram" && s.cascadeSTTProvider != "openai" && hasSoniox)
            let usingDeepgram = !usingSoniox && (s.cascadeSTTProvider == "deepgram" && hasDeepgram)

            var sttLabel = "OpenAI 锁定语种听写"
            if usingSoniox {
                let sonioxCheck = await FastCascadeSession.testSonioxConnection(key: s.sonioxKey, model: s.sonioxModel)
                switch sonioxCheck {
                case .ok(let ms):
                    let m = s.sonioxModel.isEmpty ? "stt-rt-v6" : s.sonioxModel
                    sttLabel = "Soniox \(m)（\(ms) ms）"
                case .fail(let err):
                    return err
                }
            } else if usingDeepgram {
                sttLabel = "Deepgram Nova-3"
            }

            var ttsName = s.isFishVoiceCloneReady ? "Fish 我的克隆音色(\(s.fishModel))"
                : s.cascadeTTSProvider == "cartesia" && !s.cartesiaKey.isEmpty ? "Cartesia Sonic"
                : s.cascadeTTSProvider == "elevenlabs" && !s.elevenLabsKey.isEmpty ? "ElevenLabs Flash"
                : "OpenAI 真人声"
            if s.fishVoiceCloneEnabled {
                switch await FishAudioService.testTTS(key: s.fishKey, model: s.fishModel, voiceID: s.fishVoiceID) {
                case .ok(let m, let ms):
                    ttsName = "Fish 我的克隆音色(\(m) · \(ms) ms)"
                case .okFreeFallback(let req, let ms):
                    ttsName = "Fish 免费版 s2.1-pro-free（\(req) 余额不足已自动切免费版 · \(ms) ms）"
                case .fail(let err):
                    return "Fish Audio 检测失败：\(err)"
                }
            }
            let mtModel = s.cascadeMTModel.isEmpty ? "gpt-5.4-nano" : s.cascadeMTModel
            do {
                let t0 = Date()
                _ = try await chatFast("Reply OK")
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                return "超准听写接力就绪（\(sttLabel) → \(mtModel) 整理意译 → \(ttsName)，意译 \(ms) ms）"
            } catch {
                return "\(sttLabel) 正常，但连不上意译接口（\(mtModel)）：\(error.localizedDescription)"
            }
        }

        var fishSuffix = ""
        if s.fishVoiceCloneEnabled {
            switch await FishAudioService.testTTS(key: s.fishKey, model: s.fishModel, voiceID: s.fishVoiceID) {
            case .ok(let m, let ms):
                fishSuffix = " + Fish 我的音色(\(m) · \(ms) ms) 就绪"
            case .okFreeFallback(let req, let ms):
                fishSuffix = " + Fish 免费版 s2.1-pro-free 就绪（\(req) 余额不足，通话会自动用免费版 · \(ms) ms）"
            case .fail(let err):
                return "Fish Audio 检测失败：\(err)"
            }
        }

        if s.useWebRTC {
            let rtcResult = await WebRTCVoiceSession.testConnection(
                base: s.trimmedBase, key: s.apiKey, model: s.realtimeModel, voice: s.voice
            )
            switch rtcResult {
            case .ok(let ms):
                return "WebRTC UDP 通道正常（连接 \(ms) ms），ChatGPT 真人声可用\(fishSuffix)"
            case .fail(let err):
                let wsCheck = await realtimeVoiceCheck()
                return "WebRTC 连不上（\(err)），已测 WebSocket 兜底：\(wsCheck)\(fishSuffix)"
            }
        }

        if s.usesSimultaneous {
            let liveResult = await TranslateStreamSession.testConnection(base: s.trimmedBase, key: s.apiKey)
            switch liveResult {
            case .ok(let ms): return "同传 WebSocket 正常（握手 \(ms) ms）"
            case .fail(let err): return "同传不可用：\(err)"
            }
        }
        return await realtimeVoiceCheck()
    }
}

/// Remembers until when AI speech is coming out of the speaker (for non-headset echo protection).
final class SpeakerGate: @unchecked Sendable {
    private let lock = NSLock()
    private var until = Date.distantPast

    func extend(by seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        until = max(until, Date()).addingTimeInterval(seconds)
    }

    func hold() {
        lock.lock(); defer { lock.unlock() }
        until = max(until, Date())
    }

    var isSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return Date() < until.addingTimeInterval(0.3)
    }
}

/// Event names (no audio, no keys) for diagnosing AI calls, with 5 MB auto-rotation.
enum AICallLog {
    private static let queue = DispatchQueue(label: "djonehub.ai.log")
    private static let maxBytes: UInt64 = 5 * 1024 * 1024
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DJOneHub", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ai-call.log")
    }()

    static func write(_ line: String) {
        guard !line.hasSuffix(".delta") else { return }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = f.string(from: Date())
        queue.async {
            rotateIfNeeded()
            let data = Data("\(stamp) \(line)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    private static func rotateIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64,
              size >= maxBytes else { return }
        let backup = url.deletingPathExtension().appendingPathExtension("log.1")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
    }
}

/// 24 kHz -> 8 kHz for the phone line with a proper low-pass first.
final class PhoneDecimator: @unchecked Sendable {
    private static let taps: [Float] = {
        let n = 31, fc: Float = 3_600 / 24_000
        var h = [Float](repeating: 0, count: n)
        for i in 0 ..< n {
            let m = Float(i - n / 2)
            let sinc = m == 0 ? 2 * fc : sin(2 * .pi * fc * m) / (.pi * m)
            let w = 0.54 - 0.46 * cos(2 * .pi * Float(i) / Float(n - 1))
            h[i] = sinc * w
        }
        let sum = h.reduce(0, +)
        return h.map { $0 / sum }
    }()
    private let lock = NSLock()
    private var history = [Float](repeating: 0, count: 30)
    private var phase = 0

    func process(_ data: Data) -> Data {
        lock.lock(); defer { lock.unlock() }
        let n = data.count / 2
        guard n > 0 else { return Data() }
        var x = history
        x.reserveCapacity(history.count + n)
        data.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n { x.append(Float(Int16(littleEndian: s[i]))) }
        }
        let taps = Self.taps
        var out: [Int16] = []
        out.reserveCapacity(n / 3 + 1)
        var i = history.count + phase
        while i < x.count {
            var acc: Float = 0
            let start = i - (taps.count - 1)
            for k in 0 ..< taps.count { acc += taps[k] * x[start + k] }
            out.append(Int16(max(-32_768, min(32_767, acc))))
            i += 3
        }
        phase = i - x.count
        history = Array(x.suffix(30))
        return out.withUnsafeBytes { Data($0) }
    }
}
