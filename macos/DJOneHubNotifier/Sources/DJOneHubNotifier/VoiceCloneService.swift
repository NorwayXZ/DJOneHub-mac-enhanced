import AVFoundation
import Foundation

// MARK: - Fish Audio Pay-As-You-Go Cross-Lingual Voice Cloning & Preview

struct FishVoiceItem: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let state: String
}

enum FishAudioError: LocalizedError {
    case missingKey
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: return "请先填入 Fish Audio API Key"
        case .badResponse(let msg): return msg
        }
    }
}

struct FishAudioSynthesisResult: Sendable {
    let pcm24k: Data
    let effectiveModel: String
    let fellBackToFree: Bool
}

enum FishAudioTTSTest: Sendable {
    case ok(model: String, ms: Int)
    case okFreeFallback(requested: String, ms: Int)
    case fail(String)
}

/// Handles Fish Audio pay-as-you-go API calls:
/// - List user's own cloned voices (`GET /model?self=true`)
/// - Instant 10-15s voice clone upload (`POST /model`, multipart/form-data)
/// - Real-time 24 kHz PCM synthesis (`POST /v1/tts`) for live preview & calls
enum FishAudioService {
    static let baseURL = "https://api.fish.audio"
    static let freeFallbackModel = "s2.1-pro-free"

    /// Detects Fish Audio insufficient-credit HTTP 402 so we can automatically fall back
    /// to `s2.1-pro-free` (which still uses the user's cloned `reference_id`!) without silence.
    static func isInsufficientCredit(statusCode: Int, message: String?) -> Bool {
        if statusCode == 402 { return true }
        let lower = (message ?? "").lowercased()
        return lower.contains("insufficient") && lower.contains("credit")
    }

    // MARK: Pure Parsers (unit-tested in --self-test)

    static func parseVoiceList(_ data: Data) -> [FishVoiceItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let id = (item["_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            let title = ((item["title"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            let state = ((item["state"] as? String) ?? "trained").trimmingCharacters(in: .whitespacesAndNewlines)
            return FishVoiceItem(id: id, title: title.isEmpty ? id : title, state: state)
        }
    }

    static func parseClonedVoice(_ data: Data) -> FishVoiceItem? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (json["_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { return nil }
        let title = ((json["title"] as? String) ?? "我的克隆音色").trimmingCharacters(in: .whitespacesAndNewlines)
        let state = ((json["state"] as? String) ?? "trained").trimmingCharacters(in: .whitespacesAndNewlines)
        return FishVoiceItem(id: id, title: title.isEmpty ? "我的克隆音色" : title, state: state)
    }

    /// Wraps raw mono 16-bit little-endian PCM in a standard 44-byte RIFF WAV header.
    static func buildWAV(pcm: Data, sampleRate: UInt32 = 24_000, channels: UInt16 = 1) -> Data {
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let chunkSize = 36 + dataSize

        var wav = Data(capacity: 44 + pcm.count)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        wav.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        wav.append(pcm)
        return wav
    }

    // MARK: Network Calls

    static func listMyVoices(key: String) async throws -> [FishVoiceItem] {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw FishAudioError.missingKey }
        guard let url = URL(string: "\(baseURL)/model?self=true&page_size=50&page_number=1") else {
            throw FishAudioError.badResponse("Fish Audio 地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let msg = extractError(data) ?? "HTTP \(code)"
            if code == 401 || code == 403 {
                throw FishAudioError.badResponse("Fish Audio Key 无效或未开通（\(msg)）")
            }
            throw FishAudioError.badResponse("获取音色失败（\(msg)）")
        }
        return parseVoiceList(data)
    }

    static func cloneVoice(
        key: String,
        title: String,
        audioData: Data,
        filename: String = "my-voice.wav",
        mimeType: String = "audio/wav",
        enhanceAudioQuality: Bool = true,
        transcript: String? = nil
    ) async throws -> FishVoiceItem {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw FishAudioError.missingKey }
        guard !audioData.isEmpty else { throw FishAudioError.badResponse("录音数据为空，请重新录制") }
        guard let url = URL(string: "\(baseURL)/model") else {
            throw FishAudioError.badResponse("Fish Audio 地址无效")
        }

        let boundary = "DJOneHubFish-\(UUID().uuidString)"
        var body = Data()
        func addField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        addField("type", "tts")
        addField("title", title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "我的克隆音色" : title)
        addField("description", "Cloned via DJOneHub for crisp cross-lingual phone translation")
        addField("visibility", "private")
        addField("train_mode", "fast")
        // Enable Fish Audio's server-side studio denoising & de-reverb before cloning.
        addField("enhance_audio_quality", enhanceAudioQuality ? "true" : "false")
        if let tr = transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !tr.isEmpty {
            addField("texts", tr)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"voices\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ... 299).contains(code) else {
            let msg = extractError(data) ?? "HTTP \(code)"
            throw FishAudioError.badResponse("上传克隆失败（\(msg)）")
        }
        guard let item = parseClonedVoice(data) else {
            throw FishAudioError.badResponse("克隆接口未返回音色 ID")
        }
        return item
    }

    /// Builds a consistent, telephone-optimized Fish Audio TTS JSON payload with
    /// steadier articulation (`temperature: 0.5`, `top_p: 0.7`), text normalization,
    /// and configurable speaking speed.
    static func buildTTSPayload(text: String, voiceID: String, speed: Double = 0.95) -> [String: Any] {
        let clampedSpeed = max(0.7, min(1.3, (speed * 100).rounded() / 100.0))
        var payload: [String: Any] = [
            "text": text,
            "format": "pcm",
            "sample_rate": 24_000,
            "latency": "balanced",
            "temperature": 0.5,
            "top_p": 0.7,
            "normalize": true,
            "prosody": [
                "speed": clampedSpeed,
                "volume": 0,
            ] as [String: Any],
        ]
        let vid = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vid.isEmpty { payload["reference_id"] = vid }
        return payload
    }

    static func synthesizePCM24k(key: String, model: String, voiceID: String, text: String, speed: Double = 0.95) async throws -> Data {
        try await synthesizePCM24kWithFallback(key: key, model: model, voiceID: voiceID, text: text, speed: speed).pcm24k
    }

    /// Synthesizes 24 kHz mono PCM16 using the user's cloned voice, automatically retrying
    /// with `s2.1-pro-free` when a paid model returns HTTP 402 (insufficient API credit).
    static func synthesizePCM24kWithFallback(
        key: String,
        model: String,
        voiceID: String,
        text: String,
        speed: Double = 0.95
    ) async throws -> FishAudioSynthesisResult {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw FishAudioError.missingKey }
        let requested = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "s2.1-pro" : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let first = try await synthesizeSingle(key: cleanKey, model: requested, voiceID: voiceID, text: text, speed: speed)
        if first.statusCode == 200, first.data.count >= 64 {
            return FishAudioSynthesisResult(pcm24k: first.data, effectiveModel: requested, fellBackToFree: false)
        }
        let firstMsg = extractErrorMessage(first.data) ?? "HTTP \(first.statusCode)"
        if isInsufficientCredit(statusCode: first.statusCode, message: firstMsg), requested != freeFallbackModel {
            let retry = try await synthesizeSingle(key: cleanKey, model: freeFallbackModel, voiceID: voiceID, text: text, speed: speed)
            if retry.statusCode == 200, retry.data.count >= 64 {
                return FishAudioSynthesisResult(pcm24k: retry.data, effectiveModel: freeFallbackModel, fellBackToFree: true)
            }
            let retryMsg = extractErrorMessage(retry.data) ?? "HTTP \(retry.statusCode)"
            throw FishAudioError.badResponse("Fish Audio 余额不足且免费版也失败（\(retryMsg)）")
        }
        if first.statusCode == 401 || first.statusCode == 403 {
            throw FishAudioError.badResponse("Fish Audio Key 无效或未开通（\(firstMsg)）")
        }
        throw FishAudioError.badResponse("合成失败（HTTP \(first.statusCode)：\(firstMsg)）")
    }

    /// Tiny real TTS probe so "检测当前组合" catches HTTP 402 before the user dials.
    static func testTTS(key: String, model: String, voiceID: String) async -> FishAudioTTSTest {
        let requested = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "s2.1-pro" : model.trimmingCharacters(in: .whitespacesAndNewlines)
        let t0 = Date()
        do {
            let res = try await synthesizePCM24kWithFallback(key: key, model: requested, voiceID: voiceID, text: "Hi.")
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if res.fellBackToFree {
                return .okFreeFallback(requested: requested, ms: ms)
            }
            return .ok(model: res.effectiveModel, ms: ms)
        } catch {
            return .fail(error.localizedDescription)
        }
    }

    private static func synthesizeSingle(
        key: String,
        model: String,
        voiceID: String,
        text: String,
        speed: Double = 0.95
    ) async throws -> (data: Data, statusCode: Int) {
        guard let url = URL(string: "\(baseURL)/v1/tts") else {
            throw FishAudioError.badResponse("Fish Audio 地址无效")
        }
        let payload = buildTTSPayload(text: text, voiceID: voiceID, speed: speed)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(model, forHTTPHeaderField: "model")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
    }

    static func extractErrorMessage(_ data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let msg = json["message"] as? String, !msg.isEmpty { return msg }
            if let detail = json["detail"] as? String, !detail.isEmpty { return detail }
            if let err = json["error"] as? String, !err.isEmpty { return err }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? String(raw!.prefix(180)) : nil
    }

    private static func extractError(_ data: Data) -> String? {
        extractErrorMessage(data)
    }
}

// MARK: - Dry-Voice & Telephone Clarity DSP Filters (Removes Boxy Room Reverb)

/// Direct Form II Transposed 2nd-order biquad filter for zero-allocation speech EQ.
private struct BiquadFilter {
    private let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    private var z1: Float = 0, z2: Float = 0

    static func highPass(sampleRate: Double, freq: Double, q: Double = 0.7071) -> BiquadFilter {
        let w0 = 2.0 * .pi * freq / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        return BiquadFilter(
            b0: Float(((1.0 + cosW) / 2.0) / a0),
            b1: Float((-(1.0 + cosW)) / a0),
            b2: Float(((1.0 + cosW) / 2.0) / a0),
            a1: Float((-2.0 * cosW) / a0),
            a2: Float((1.0 - alpha) / a0)
        )
    }

    static func lowPass(sampleRate: Double, freq: Double, q: Double = 0.7071) -> BiquadFilter {
        let w0 = 2.0 * .pi * freq / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        return BiquadFilter(
            b0: Float(((1.0 - cosW) / 2.0) / a0),
            b1: Float((1.0 - cosW) / a0),
            b2: Float(((1.0 - cosW) / 2.0) / a0),
            a1: Float((-2.0 * cosW) / a0),
            a2: Float((1.0 - alpha) / a0)
        )
    }

    static func peakingEQ(sampleRate: Double, freq: Double, q: Double, gainDB: Double) -> BiquadFilter {
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * .pi * freq / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha / a
        return BiquadFilter(
            b0: Float((1.0 + alpha * a) / a0),
            b1: Float((-2.0 * cosW) / a0),
            b2: Float((1.0 - alpha * a) / a0),
            a1: Float((-2.0 * cosW) / a0),
            a2: Float((1.0 - alpha / a) / a0)
        )
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// Cleans a 24 kHz mono PCM16 voice sample before uploading for voice cloning:
/// removes low-end rumble (<95 Hz), trims boxy room mud (~300 Hz), gently lifts
/// vocal clarity (~3 kHz), trims leading/trailing dead room air, and normalizes loudness.
enum VoiceSampleProcessor {
    static func cleanForCloning(_ pcm24k: Data) -> Data {
        let n = pcm24k.count / 2
        guard n > 120 else { return pcm24k }

        var samples = [Float](repeating: 0, count: n)
        pcm24k.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< n {
                samples[i] = Float(Int16(littleEndian: s[i])) / 32_768.0
            }
        }

        // 1. De-boom + de-box + subtle presence EQ
        var hp = BiquadFilter.highPass(sampleRate: 24_000, freq: 95, q: 0.7071)
        var boxCut = BiquadFilter.peakingEQ(sampleRate: 24_000, freq: 300, q: 1.2, gainDB: -2.5)
        var presence = BiquadFilter.peakingEQ(sampleRate: 24_000, freq: 3_000, q: 1.0, gainDB: 2.0)
        for i in 0 ..< n {
            var v = hp.process(samples[i])
            v = boxCut.process(v)
            v = presence.process(v)
            samples[i] = v
        }

        // 2. Trim dead leading/trailing room noise (keep 120 ms gentle margin)
        let threshold: Float = 0.012
        let margin = 2_880 // 120 ms @ 24 kHz
        let firstActive = samples.firstIndex(where: { abs($0) >= threshold }) ?? 0
        let lastActive = samples.lastIndex(where: { abs($0) >= threshold }) ?? (n - 1)
        let start = max(0, firstActive - margin)
        let end = min(n - 1, lastActive + margin)
        if end > start + 24_000 { // keep full sample if shorter than 1 s
            samples = Array(samples[start ... end])
        }

        // 3. Normalize active RMS to clean -16 dBFS (0.158) with soft peak protection
        var sumSq: Double = 0
        var activeCount = 0
        for v in samples where abs(v) >= 0.008 {
            sumSq += Double(v * v)
            activeCount += 1
        }
        let rms = activeCount > 0 ? sqrt(sumSq / Double(activeCount)) : 0
        let gain: Float = rms > 0.002 ? Float(min(8.0, 0.158 / rms)) : 1.0

        var out = [Int16](repeating: 0, count: samples.count)
        for i in 0 ..< samples.count {
            let boosted = samples[i] * gain
            // Gentle soft limiter above 0.85 so peaks never clip harshly
            let limited: Float = abs(boosted) > 0.85
                ? (boosted > 0 ? 0.85 + 0.12 * tanh((boosted - 0.85) / 0.12) : -0.85 + 0.12 * tanh((boosted + 0.85) / 0.12))
                : boosted
            out[i] = Int16(max(-32_767, min(32_767, limited * 32_767.0))).littleEndian
        }
        return out.withUnsafeBytes { Data($0) }
    }
}

/// Real-time 24 kHz streaming EQ applied to cloned outbound speech before 8 kHz
/// phone decimation: carves out hollow small-room resonance (~320 Hz + <180 Hz)
/// and lifts English consonant clarity (~2.6 kHz) so the caller hears crisp, close-mic speech.
final class TelephoneVoiceClarityFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var hp = BiquadFilter.highPass(sampleRate: 24_000, freq: 180, q: 0.7071)
    private var boxCut = BiquadFilter.peakingEQ(sampleRate: 24_000, freq: 320, q: 1.1, gainDB: -3.5)
    private var presence = BiquadFilter.peakingEQ(sampleRate: 24_000, freq: 2_600, q: 1.0, gainDB: 3.5)

    func process(_ pcm24k: Data) -> Data {
        let n = pcm24k.count / 2
        guard n > 0 else { return pcm24k }
        return lock.withLock {
            var out = [Int16](repeating: 0, count: n)
            pcm24k.withUnsafeBytes { raw in
                let s = raw.bindMemory(to: Int16.self)
                for i in 0 ..< n {
                    var v = Float(Int16(littleEndian: s[i])) / 32_768.0
                    v = hp.process(v)
                    v = boxCut.process(v)
                    v = presence.process(v)
                    // Smooth C1-continuous soft-clipper above knee=0.85 (no discontinuity cliff)
                    let knee: Float = 0.85
                    let mag = abs(v)
                    let shaped: Float = mag > knee
                        ? (v > 0 ? 1 : -1) * (knee + (1 - knee) * tanh((mag - knee) / (1 - knee)))
                        : v
                    out[i] = Int16(max(-32_767, min(32_767, shaped * 32_767.0))).littleEndian
                }
            }
            return out.withUnsafeBytes { Data($0) }
        }
    }
}

// MARK: - In-App 10-15s Microphone Recorder & WAV Preview Player

/// Thread-safe audio capture accumulator off the main actor.
private final class VoiceSampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pcm24k = Data()
    private var samplePos = 0.0
    private var sampleBuf: [Float] = []
    private var lastSampleRate = 0.0
    // 4th-order Butterworth anti-aliasing low-pass (<10.5 kHz) before decimation to 24 kHz.
    private var aaLP1: BiquadFilter?
    private var aaLP2: BiquadFilter?

    func reset() {
        lock.withLock {
            pcm24k.removeAll(keepingCapacity: true)
            sampleBuf.removeAll(keepingCapacity: true)
            samplePos = 0
            lastSampleRate = 0
            aaLP1 = nil
            aaLP2 = nil
        }
    }

    func drainPCM24k() -> Data {
        lock.withLock {
            let copy = pcm24k
            pcm24k.removeAll(keepingCapacity: false)
            sampleBuf.removeAll(keepingCapacity: false)
            samplePos = 0
            lastSampleRate = 0
            aaLP1 = nil
            aaLP2 = nil
            return copy
        }
    }

    /// Resamples incoming microphone frames to 24 kHz mono PCM16 and returns normalized RMS (0..1).
    func ingest(_ buffer: AVAudioPCMBuffer) -> Double? {
        guard let channels = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let chCount = Int(buffer.format.channelCount)
        guard frames > 0, chCount > 0 else { return nil }
        let sr = buffer.format.sampleRate

        var mono = [Float](repeating: 0, count: frames)
        var sumSq: Float = 0
        for c in 0 ..< chCount {
            let ptr = channels[c]
            for i in 0 ..< frames {
                mono[i] += ptr[i] / Float(chCount)
            }
        }
        for i in 0 ..< frames { sumSq += mono[i] * mono[i] }
        let rms = min(1.0, Double(sqrt(sumSq / Float(frames))) * 4.5)

        lock.withLock {
            if sr != lastSampleRate {
                sampleBuf.removeAll(keepingCapacity: true)
                samplePos = 0
                lastSampleRate = sr
                if sr > 24_500 {
                    // Cascade two 2nd-order sections for a steep 4th-order anti-alias rolloff
                    // below the 12 kHz Nyquist frequency of 24 kHz output.
                    aaLP1 = BiquadFilter.lowPass(sampleRate: sr, freq: 10_500, q: 0.5412)
                    aaLP2 = BiquadFilter.lowPass(sampleRate: sr, freq: 10_500, q: 1.3066)
                } else {
                    aaLP1 = nil
                    aaLP2 = nil
                }
            }
            if var lp1 = aaLP1, var lp2 = aaLP2 {
                for i in 0 ..< frames {
                    mono[i] = lp2.process(lp1.process(mono[i]))
                }
                aaLP1 = lp1
                aaLP2 = lp2
            }
            sampleBuf.append(contentsOf: mono)
            let step = sr / 24_000.0
            var chunk = Data()
            chunk.reserveCapacity(Int(Double(frames) / step) * 2 + 4)
            while samplePos + 1 < Double(sampleBuf.count) {
                let lo = Int(samplePos)
                let frac = Float(samplePos - Double(lo))
                let v = sampleBuf[lo] * (1 - frac) + sampleBuf[lo + 1] * frac
                var s = Int16(max(-1, min(1, v)) * Float(Int16.max)).littleEndian
                withUnsafeBytes(of: &s) { chunk.append(contentsOf: $0) }
                samplePos += step
            }
            let consumed = max(0, min(Int(samplePos), sampleBuf.count - 1))
            if consumed > 0 {
                sampleBuf.removeFirst(consumed)
                samplePos -= Double(consumed)
            }
            if !chunk.isEmpty { pcm24k.append(chunk) }
        }
        return rms
    }
}

/// Lightweight macOS microphone recorder for capturing a clean 10-15 second
/// Chinese voice sample right inside Settings (24 kHz mono PCM16 -> WAV).
@MainActor
final class VoiceSampleRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsedSeconds: Double = 0
    @Published private(set) var inputLevel: Double = 0
    @Published private(set) var isPlayingPreview = false
    @Published private(set) var usedVoiceIsolation = false

    private var engine: AVAudioEngine?
    private let capture = VoiceSampleBuffer()
    private var timer: Timer?
    private var startedAt: Date?
    private var previewPlayer: AVAudioPlayer?

    deinit {
        timer?.invalidate()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        previewPlayer?.stop()
    }

    func startRecording() throws {
        stopPreview()
        stopEngineOnly()
        capture.reset()

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Enable Apple's VoiceProcessingIO so built-in Mac mics suppress room echo/reverb
        // right at capture (falls back gracefully on external devices that disallow VPIO).
        var vpioEnabled = false
        do {
            try input.setVoiceProcessingEnabled(true)
            input.isVoiceProcessingBypassed = false
            input.isVoiceProcessingAGCEnabled = true
            vpioEnabled = input.isVoiceProcessingEnabled
        } catch {
            vpioEnabled = false
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw FishAudioError.badResponse("没有可用的麦克风输入设备")
        }
        let tapSize = AVAudioFrameCount(max(512, Int(format.sampleRate / 25)))
        let bufRef = capture
        input.installTap(onBus: 0, bufferSize: tapSize, format: format) { [weak self] buf, _ in
            guard let rms = bufRef.ingest(buf) else { return }
            Task { @MainActor [weak self] in
                self?.inputLevel = rms
            }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        startedAt = Date()
        elapsedSeconds = 0
        inputLevel = 0
        usedVoiceIsolation = vpioEnabled
        isRecording = true

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, let t0 = self.startedAt else { return }
                self.elapsedSeconds = Date().timeIntervalSince(t0)
            }
        }
    }

    /// Stops recording, cleans room mud/boom & normalizes loudness, and returns a 24 kHz mono WAV.
    func stopAndExportWAV() -> Data {
        stopEngineOnly()
        isRecording = false
        inputLevel = 0
        let raw = capture.drainPCM24k()
        let cleaned = VoiceSampleProcessor.cleanForCloning(raw)
        return FishAudioService.buildWAV(pcm: cleaned, sampleRate: 24_000, channels: 1)
    }

    func cancelRecording() {
        stopEngineOnly()
        isRecording = false
        elapsedSeconds = 0
        inputLevel = 0
        capture.reset()
    }

    func playPreviewPCM24k(_ pcm: Data) throws {
        stopPreview()
        let wav = FishAudioService.buildWAV(pcm: pcm, sampleRate: 24_000, channels: 1)
        let player = try AVAudioPlayer(data: wav)
        player.prepareToPlay()
        player.play()
        previewPlayer = player
        isPlayingPreview = true
        let dur = max(0.5, player.duration)
        DispatchQueue.main.asyncAfter(deadline: .now() + dur + 0.15) { [weak self] in
            if self?.previewPlayer === player {
                self?.isPlayingPreview = false
            }
        }
    }

    func stopPreview() {
        previewPlayer?.stop()
        previewPlayer = nil
        isPlayingPreview = false
    }

    private func stopEngineOnly() {
        timer?.invalidate()
        timer = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }
}

private extension NSLock {
    @discardableResult
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
