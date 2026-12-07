import SwiftUI

struct IPQSSettings: Decodable {
    var configured: Bool
    var keyHint: String? = nil
    var credits: Int? = nil
    var usage: Int? = nil
    var error: String? = nil
    enum CodingKeys: String, CodingKey {
        case configured, credits, usage, error
        case keyHint = "key_hint"
    }
}

struct CleanIPSettings: Codable, Equatable {
    var maxIPQS: Int
    var maxScamalytics: Int
    var source: String? = nil
    enum CodingKeys: String, CodingKey {
        case source
        case maxIPQS = "max_ipqs", maxScamalytics = "max_scamalytics"
    }
}

extension DJOneHubAPI {
    func cleanIPSettings() async throws -> CleanIPSettings { try await get(path: "api/fraud/clean") }
    func setCleanIPSettings(_ value: CleanIPSettings) async throws -> CleanIPSettings {
        try await postDecoded(path: "api/fraud/clean", body: CleanIPSettings(maxIPQS: value.maxIPQS, maxScamalytics: value.maxScamalytics))
    }
    func ipqsSettings() async throws -> IPQSSettings {
        try await get(path: "api/fraud/ipqs")
    }
    func setIPQSKey(_ key: String) async throws -> IPQSSettings {
        struct Body: Encodable { var api_key: String }
        return try await postDecoded(path: "api/fraud/ipqs", body: Body(api_key: key), timeout: 25)
    }
}

/// 设置 → IP 欺诈值：Scamalytics 始终启用；填入 IPQualityScore API Key 后自动加查 IPQS。
struct FraudScoreSettingsPanel: View {
    private var api: DJOneHubAPI { DJOneHubAPI.shared }
    @State private var settings: IPQSSettings?
    @State private var draft = ""
    @State private var editing = false
    @State private var busy = false
    @State private var message: String?
    @State private var clean: CleanIPSettings?
    @State private var cleanSaveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每个出口 IP 都会经宽带查询 Scamalytics 欺诈值，不花蜂窝流量。填入 IPQualityScore 的 API Key 后会自动同时查询 IPQS，留空则不查。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("IPQS API Key").font(.system(size: 13, weight: .medium))
                Spacer(minLength: 4)
                if settings?.configured == true && !editing {
                    Text(settings?.keyHint ?? "已填写").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    Button("更换") { draft = ""; editing = true }.controlSize(.small)
                    Button("移除", role: .destructive) { Task { await save("") } }.controlSize(.small).disabled(busy)
                } else {
                    SecureField("粘贴 API Key，留空即不启用", text: $draft)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit { Task { await save(draft) } }
                    Button("保存") { Task { await save(draft) } }
                        .controlSize(.small).disabled(busy || draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    if editing { Button("取消") { editing = false; draft = "" }.controlSize(.small) }
                }
                if busy { ProgressView().controlSize(.small) }
            }
            if let settings, settings.configured {
                if let credits = settings.credits {
                    Text("已启用 IPQS · 账户剩余额度 \(credits) 次" + (settings.usage.map { " · 已用 \($0) 次" } ?? "") + "。只查新 IP、当前 IP 每天一次和最近 10 个历史 IP。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                } else if let error = settings.error {
                    Text("已填写，但暂时无法连接 IPQS：" + error).font(.system(size: 10)).foregroundStyle(.orange)
                }
            }
            if let message { Text(message).font(.system(size: 10)).foregroundStyle(.orange) }
            if let value = clean {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("干净 IP 标准（代理页「换干净 IP」用）").font(.system(size: 13, weight: .medium))
                    HStack(spacing: 18) {
                        Stepper("IPQS ≤ \(value.maxIPQS)", value: limitBinding(\.maxIPQS), in: 1...100, step: 5)
                        Stepper("Scamalytics ≤ \(value.maxScamalytics)", value: limitBinding(\.maxScamalytics), in: 1...100, step: 5)
                    }.font(.system(size: 12))
                    Text(value.source == "ipqs" ? "已填 IPQS Key：按 IPQS 判断（75 以上 IPQS 视为可疑）。" : "没填 IPQS Key：按 Scamalytics 判断。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            settings = try? await api.ipqsSettings()
            clean = try? await api.cleanIPSettings()
        }
        .onDisappear {
            cleanSaveTask?.cancel()
            cleanSaveTask = nil
        }
    }

    private func limitBinding(_ key: WritableKeyPath<CleanIPSettings, Int>) -> Binding<Int> {
        Binding(get: { clean?[keyPath: key] ?? 0 }, set: { newValue in
            guard var next = clean else { return }
            next[keyPath: key] = newValue
            clean = next
            cleanSaveTask?.cancel()
            cleanSaveTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                do {
                    let saved = try await api.setCleanIPSettings(next)
                    if !Task.isCancelled {
                        clean = saved
                        message = nil
                    }
                } catch {
                    if !Task.isCancelled {
                        message = error.localizedDescription
                    }
                }
            }
        })
    }

    private func save(_ key: String) async {
        busy = true
        defer { busy = false }
        do {
            settings = try await api.setIPQSKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
            message = nil
            editing = false
            draft = ""
        } catch {
            message = error.localizedDescription
        }
    }
}
