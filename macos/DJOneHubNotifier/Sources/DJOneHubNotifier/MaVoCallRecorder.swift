import Foundation

/// A deliberately isolated observer for the MaVo media route. It never runs
/// in a UAC IOProc or playback callback: the media loop merely hands it PCM
/// copies and this serial queue performs all file I/O.
final class MaVoCallRecorder {
    private static let filenameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    private let queue = DispatchQueue(label: "app.djonehub.mavo.recording", qos: .utility)
    private let lock = NSLock()
    private var file: FileHandle?
    private var url: URL?
    private var byteCount: UInt64 = 0
    private var generation: UInt64 = 0
    private var pendingBlocks = 0
    private let maximumPendingBlocks = 64
    // Accessed only on `queue`. Decouples near-end (uplink) arrival ticks from
    // 64 ms far-end (downlink) ticks so near-end frames arriving between downlink
    // chunks are buffered and interleaved without stretching the WAV timeline.
    private var nearBuffer = Data()
    private let maximumNearBufferBytes = 8_000 * 2 // 1 s safety cap

    var isRecording: Bool { lock.withLock { file != nil } }

    func start() throws -> String {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DJOneHub/recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.filenameFormatter.string(from: Date())
        let target = directory.appendingPathComponent("通话录音_\(stamp).wav")
        let header = wavHeader(dataBytes: 0)
        FileManager.default.createFile(atPath: target.path, contents: header)
        let handle = try FileHandle(forWritingTo: target)
        // FileHandle(forWritingTo:) opens at offset 0 — seek past the 44-byte
        // WAV header so PCM writes never overwrite the header.
        try handle.seekToEnd()
        let gen: UInt64 = lock.withLock {
            file?.closeFile()
            generation &+= 1
            file = handle
            url = target
            byteCount = 0
            pendingBlocks = 0
            return generation
        }
        queue.async { [weak self] in
            guard let self else { return }
            let current = self.lock.withLock { self.generation }
            if current == gen {
                self.nearBuffer.removeAll(keepingCapacity: true)
            }
        }
        return target.path
    }

    func enqueue(far: Data, near: Data) {
        guard !far.isEmpty || !near.isEmpty else { return }
        lock.lock()
        guard file != nil, pendingBlocks < maximumPendingBlocks else { lock.unlock(); return }
        pendingBlocks += 1
        let gen = generation
        lock.unlock()
        queue.async { [weak self] in
            defer { self?.lock.withLock { self?.pendingBlocks = max(0, (self?.pendingBlocks ?? 1) - 1) } }
            guard let self else { return }
            guard self.lock.withLock({ self.file != nil && self.generation == gen }) else { return }

            if !near.isEmpty {
                self.nearBuffer.append(near)
                if self.nearBuffer.count > self.maximumNearBufferBytes {
                    let excess = self.nearBuffer.count - self.maximumNearBufferBytes
                    // Keep 2-byte PCM16 alignment.
                    self.nearBuffer.removeFirst(excess & ~1)
                }
            }

            // The module downlink is the primary clock source. Buffer near-end
            // frames that arrive on ticks with downlinkFrames == 0, and interleave
            // them as soon as the next downlink chunk arrives (or flush if
            // downlink has been absent long enough for >256 ms of near-end audio).
            let farFrames = far.count / 2
            let frames: Int
            if farFrames > 0 {
                frames = farFrames
            } else if self.nearBuffer.count >= 2_048 * 2 {
                frames = self.nearBuffer.count / 2
            } else {
                return
            }

            let nearTakeBytes = min(frames * 2, self.nearBuffer.count & ~1)
            let nearSlice = nearTakeBytes > 0 ? self.nearBuffer.prefix(nearTakeBytes) : Data()
            if nearTakeBytes > 0 {
                self.nearBuffer.removeFirst(nearTakeBytes)
            }

            let interleaved = Self.interleave(far: far, near: Data(nearSlice), frames: frames)
            self.lock.withLock {
                guard let file = self.file, self.generation == gen else { return }
                file.write(interleaved)
                self.byteCount += UInt64(interleaved.count)
            }
        }
    }

    func stop(completion: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            guard let self else { DispatchQueue.main.async { completion(nil) }; return }
            let trailingFrames = self.nearBuffer.count / 2
            let trailing = trailingFrames > 0
                ? Self.interleave(far: Data(), near: self.nearBuffer, frames: trailingFrames)
                : Data()
            self.nearBuffer.removeAll(keepingCapacity: false)
            let result: String? = self.lock.withLock {
                guard let file = self.file, let url = self.url else { return nil }
                if !trailing.isEmpty {
                    file.write(trailing)
                    self.byteCount += UInt64(trailing.count)
                }
                file.synchronizeFile()
                try? file.seek(toOffset: 0)
                try? file.write(contentsOf: self.wavHeader(dataBytes: self.byteCount))
                file.closeFile()
                self.file = nil
                self.url = nil
                self.byteCount = 0
                return url.path
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func interleave(far: Data, near: Data, frames: Int) -> Data {
        var interleaved = Data(capacity: frames * 4)
        for index in 0 ..< frames {
            let offset = index * 2
            interleaved.append(offset + 1 < far.count ? far[offset] : 0)
            interleaved.append(offset + 1 < far.count ? far[offset + 1] : 0)
            interleaved.append(offset + 1 < near.count ? near[offset] : 0)
            interleaved.append(offset + 1 < near.count ? near[offset + 1] : 0)
        }
        return interleaved
    }

    private func wavHeader(dataBytes: UInt64) -> Data {
        var data = Data()
        func text(_ value: String) { data.append(value.data(using: .ascii)!) }
        func u16(_ value: UInt16) { var v = value.littleEndian; data.append(Data(bytes: &v, count: 2)) }
        func u32(_ value: UInt32) { var v = value.littleEndian; data.append(Data(bytes: &v, count: 4)) }
        text("RIFF"); u32(UInt32(min(dataBytes + 36, UInt64(UInt32.max)))); text("WAVEfmt ")
        u32(16); u16(1); u16(2); u32(8_000); u32(32_000); u16(4); u16(16)
        text("data"); u32(UInt32(min(dataBytes, UInt64(UInt32.max))))
        return data
    }
}
