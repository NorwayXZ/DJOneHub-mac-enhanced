import SwiftUI
import AppKit

struct ProxyIPVisit: Decodable, Equatable {
    var ip: String
    var firstSeen: String
    var lastSeen: String
    var location: String
    var isp: String
    var fraudScore: Int? = nil
    var fraudRisk: String? = nil
    var ipqsScore: Int? = nil
    var ipqsFlags: [String]? = nil
    enum CodingKeys: String, CodingKey {
        case ip, location, isp
        case firstSeen = "first_seen", lastSeen = "last_seen"
        case fraudScore = "fraud_score", fraudRisk = "fraud_risk"
        case ipqsScore = "ipqs_score", ipqsFlags = "ipqs_flags"
    }
}

/// Earlier uses of the current exit IP by any module, kept permanently on this Mac.
struct IPRecord: Decodable, Equatable {
    struct Use: Decodable, Equatable {
        var start: String
        var end: String
        var module: String? = nil
        var card: String? = nil
    }
    var uses: Int
    var first: String? = nil
    var recent: [Use]? = nil
}

struct CellularProxyStatus: Decodable, Equatable {
    var ipRecord: IPRecord? = nil
    var ipSource: String? = nil
    var history: [ProxyIPVisit]? = nil
    var historyError: String? = nil
    var location: String? = nil
    var isp: String? = nil
    var checkedAt: String? = nil
    var locationError: String? = nil
    var running: Bool
    var address: String
    var interface: String
    var publicIP: String
    var publicIPv6: String? = nil
    var previousIP: String
    var phase: String
    var reconnectSeconds: Double? = nil
    var reconnectAttempts: Int? = nil
    var autoStart: Bool? = nil
    var reconnectMode: String? = nil
    var reconnectMax: Int? = nil
    var reconnectNote: String? = nil
    var reconnectTried: [String]? = nil
    var avoidHours: Int? = nil
    var error: String
    var connections: Int
    var uploaded: UInt64
    var downloaded: UInt64
    var networkIssue: NetworkIssue? = nil
    enum CodingKeys: String, CodingKey {
        case location, isp, history
        case networkIssue = "network_issue", ipRecord = "ip_record"
        case reconnectSeconds = "reconnect_seconds", reconnectAttempts = "reconnect_attempts"
        case autoStart = "auto_start"
        case reconnectMode = "reconnect_mode", reconnectMax = "reconnect_max", reconnectNote = "reconnect_note"
        case reconnectTried = "reconnect_tried", avoidHours = "avoid_hours"
        case historyError = "history_error"
        case ipSource = "ip_source"
        case checkedAt = "checked_at", locationError = "location_error"
        case running, address, interface, phase, error, connections, uploaded, downloaded
        case publicIP = "public_ip", publicIPv6 = "public_ipv6", previousIP = "previous_ip"
    }
}

struct FleetModule: Decodable, Identifiable, Equatable {
    var id: String
    var name: String
    var port: Int
    var identity: String
    var connected: Bool
    var needsConfirmation: Bool
    var generation: String
    var interface: String
    var error: String
    var proxy: CellularProxyStatus?
    var address: String { "127.0.0.1:\(port)" }
    enum CodingKeys: String, CodingKey {
        case id, name, port, identity, connected, generation, interface, error, proxy
        case needsConfirmation = "needs_confirmation"
    }
}
struct FleetSnapshot: Decodable, Equatable { var modules: [FleetModule]; var error: String }
struct ModuleModeStatus: Decodable {
    var enabled: Bool
    var switchAvailable: Bool
    enum CodingKeys: String, CodingKey { case enabled; case switchAvailable = "switch_available" }
}

extension DJOneHubAPI {
    func moduleMode() async throws -> ModuleModeStatus { try await get(path: "api/module-mode") }
    func switchModuleMode(_ enabled: Bool) async throws {
        struct Mode: Encodable { var enabled: Bool; var confirm = true }
        struct Reply: Decodable { var restarting: Bool }
        let _: Reply = try await postDecoded(path: "api/module-mode", body: Mode(enabled: enabled))
    }
    func fleetStatus() async throws -> FleetSnapshot { try await get(path: "api/modules") }
    func confirmModule(_ id: String, generation: String) async throws {
        struct Confirmation: Encodable { var generation: String }
        struct Reply: Decodable { var confirmed: Bool }
        let _: Reply = try await postDecoded(path: "api/modules/\(id)/confirm", body: Confirmation(generation: generation))
    }
    func renameModule(_ id: String, name: String) async throws {
        struct Rename: Encodable { var name: String }
        var request = makeRequest("api/modules/\(id)")
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Rename(name: name))
        request.timeoutInterval = 10
        let (data, http) = try await perform(request)
        try Self.requireSuccess(http, data: data)
    }
    func proxyStatus() async throws -> CellularProxyStatus {
        try await get(path: "api/proxy")
    }
    func proxyAction(_ action: String, confirm: Bool = false, moduleID: String? = nil, avoidHours: Int? = nil) async throws -> CellularProxyStatus {
        struct Action: Encodable {
            var action: String; var confirm: Bool; var avoidHours: Int?
            enum CodingKeys: String, CodingKey { case action, confirm; case avoidHours = "avoid_hours" }
        }
        return try await postDecoded(path: moduleID.map { "api/modules/\($0)/proxy" } ?? "api/proxy", body: Action(action: action, confirm: confirm, avoidHours: avoidHours), timeout: 25)
    }
}

@MainActor
final class ProxyCenter: ObservableObject {
    @Published var status: CellularProxyStatus? { didSet { notifySummaryIfChanged() } }
    @Published var modules: [FleetModule] = []
    @Published var fleetMode = false
    @Published var selectedID: String? = UserDefaults.standard.string(forKey: "djonehub.selectedModule")
    @Published var error: String?
    @Published private var busyIDs: Set<String> = []
    /// The button the user pressed, while it runs: shown with a seconds counter.
    @Published var activeAction: (title: String, started: Date)?
    var previewOnly = false
    var onStatusChange: ((CellularProxyStatus?) -> Void)?
    let api: DJOneHubAPI
    private var modeCheckedOnce = false
    private var lastModeCheck: Date = .distantPast
    private var lastReportedSummary: CellularProxyStatus?
    init(api: DJOneHubAPI) { self.api = api }
    var busy: Bool { busyIDs.contains(selectedID ?? "legacy") }
    var selected: FleetModule? { modules.first { $0.id == selectedID } }
    var runningCount: Int { modules.filter { $0.proxy?.running == true }.count }
    var unavailable: Bool { previewOnly || (fleetMode && (selected?.connected != true || selected?.needsConfirmation == true || selected?.proxy == nil)) }
    private var summaryStatus: CellularProxyStatus? {
        guard fleetMode else { return status }
        var summary = status ?? emptyStatus("127.0.0.1:10909")
        summary.running = runningCount > 0
        summary.phase = modules.contains { $0.proxy?.phase == "reconnecting" } ? "reconnecting" : ""
        return summary
    }
    private func notifySummaryIfChanged() {
        let current = summaryStatus
        if current != lastReportedSummary {
            lastReportedSummary = current
            onStatusChange?(current)
        }
    }
    private func emptyStatus(_ address: String) -> CellularProxyStatus {
        CellularProxyStatus(running: false, address: address, interface: "", publicIP: "", previousIP: "", phase: "", error: "", connections: 0, uploaded: 0, downloaded: 0)
    }
    private func applySelection() {
        let next = selected?.proxy ?? emptyStatus(selected?.address ?? "127.0.0.1:10909")
        if status != next {
            status = next
        } else {
            notifySummaryIfChanged()
        }
    }
    /// Changes when the pages should reload for another module.
    var scopeKey: String { fleetMode ? "module-" + (selectedID ?? "") : "single" }
    private func applyScope() {
        ModuleScope.current = fleetMode && !previewOnly ? selectedID : nil
    }
    func select(_ id: String) {
        if selectedID != id { selectedID = id }
        applyScope()
        if !previewOnly { UserDefaults.standard.set(id, forKey: "djonehub.selectedModule") }
        let nextError = selected?.error.isEmpty == false ? selected?.error : nil
        if error != nextError { error = nextError }
        applySelection()
    }
    func refresh(forceModeCheck: Bool = true) async {
        guard !previewOnly else { return }
        var attemptedProxyStatus = false
        do {
            let shouldCheckMode = forceModeCheck || !modeCheckedOnce || Date().timeIntervalSince(lastModeCheck) >= 15
            if shouldCheckMode {
                let mode = try await api.moduleMode()
                modeCheckedOnce = true
                lastModeCheck = Date()
                if fleetMode != mode.enabled {
                    fleetMode = mode.enabled
                }
            }
            if !fleetMode {
                applyScope()
                if !modules.isEmpty { modules = [] }
                attemptedProxyStatus = true
                let next = try await api.proxyStatus()
                if status != next { status = next }
                if error != nil { error = nil }
                return
            }
            let fleet = try await api.fleetStatus()
            if !fleetMode { fleetMode = true }
            if modules != fleet.modules { modules = fleet.modules }
            // Keep the choice while that module is plugged in; otherwise show a connected one.
            if selected?.connected != true, let connected = modules.first(where: { $0.connected }) ?? modules.first {
                if selectedID != connected.id { selectedID = connected.id }
            }
            applyScope()
            let nextError = !fleet.error.isEmpty ? fleet.error : (selected?.error.isEmpty == false ? selected?.error : nil)
            if error != nextError { error = nextError }
            applySelection()
            notifySummaryIfChanged()
        } catch {
            // Re-check module mode on next tick in case the daemon switched mode or restarted,
            // but NEVER overwrite fleetMode = false on a transient error!
            modeCheckedOnce = false
            // Fallback to single-module proxyStatus ONLY for older daemons lacking /api/module-mode (404),
            // and never immediately retry proxyStatus() after it already failed.
            if !attemptedProxyStatus, !fleetMode, case APIError.http(404, _) = error {
                do {
                    let next = try await api.proxyStatus()
                    if status != next { status = next }
                    if self.error != nil { self.error = nil }
                    return
                } catch {
                    let msg = error.localizedDescription
                    if self.error != msg { self.error = msg }
                    if status != nil { status = nil }
                    return
                }
            }
            let msg = error.localizedDescription
            if self.error != msg { self.error = msg }
            if fleetMode {
                if !modules.isEmpty { modules = [] }
            }
            if status != nil { status = nil }
        }
    }
    func act(_ action: String, confirm: Bool = false, avoidHours: Int? = nil) async {
        guard !previewOnly else { return }
        let id = fleetMode ? selectedID : nil
        let key = id ?? "legacy"
        // Stopping further segment/clean attempts must work while the reconnect keeps the module busy,
        // and must NOT prematurely clear busyIDs or activeAction owned by the in-flight reconnect!
        let isStopReconnect = action == "stop_reconnect"
        guard isStopReconnect || !busyIDs.contains(key), !unavailable else { return }
        let title = Self.actionTitle(action)
        if !isStopReconnect {
            busyIDs.insert(key)
            activeAction = (title, Date())
        }
        Toast.shared.show(title + "…", .progress)
        defer {
            if !isStopReconnect {
                busyIDs.remove(key)
                activeAction = nil
            }
        }
        do {
            let result = try await api.proxyAction(action, confirm: confirm, moduleID: id, avoidHours: avoidHours)
            if id == selectedID || !fleetMode {
                if status != result { status = result }
                if error != nil { error = nil }
            }
            await refresh(forceModeCheck: false)
            Toast.shared.show(Self.actionDone(action, status: status), status?.error.isEmpty == false ? .failure : .success)
        } catch {
            if id == selectedID || !fleetMode { self.error = error.localizedDescription }
            Toast.shared.show(title + "失败：" + error.localizedDescription, .failure)
        }
    }
    static func actionTitle(_ action: String) -> String {
        switch action {
        case "start": return "正在启动蜂窝代理"
        case "stop": return "正在停止代理"
        case "probe": return "正在检测出口 IP"
        case "reconnect": return "正在重连并换 IP"
        case "reconnect_clean": return "正在换干净 IP"
        case "reconnect_segment": return "正在换到新网段"
        case "stop_reconnect": return "正在停止后续尝试"
        default: return "正在处理"
        }
    }
    static func actionDone(_ action: String, status: CellularProxyStatus?) -> String {
        if let error = status?.error, !error.isEmpty { return error }
        let ip = status?.publicIP.isEmpty == false ? status!.publicIP : nil
        switch action {
        case "start": return status?.running == true ? "代理已启动" + (ip.map { "，出口 " + $0 } ?? "") : "代理没能启动，请看页面上的提示"
        case "stop": return "代理已停止"
        case "probe": return ip.map { "出口 IP：" + $0 } ?? "没检测到出口 IP"
        case "stop_reconnect": return "已停止后续尝试"
        default: return ip.map { "完成，现在的出口 IP：" + $0 } ?? "已完成"
        }
    }
    func confirmSelected() async {
        guard !previewOnly, let module = selected else { return }
        Toast.shared.show("正在确认设备绑定…", .progress)
        do { try await api.confirmModule(module.id, generation: module.generation); await refresh(); Toast.shared.show("已绑定 " + module.name + "，十几秒后可以使用", .success) }
        catch { self.error = error.localizedDescription; Toast.shared.show("绑定失败：" + error.localizedDescription, .failure) }
    }
    func renameSelected(_ name: String) async {
        guard !previewOnly, let id = selectedID else { return }
        do { try await api.renameModule(id, name: name); await refresh() }
        catch { self.error = error.localizedDescription }
    }
    func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("socks5h://" + (selected?.address ?? status?.address ?? "127.0.0.1:10909"), forType: .string)
    }
    var reconnecting: Bool { status?.phase == "reconnecting" }
    /// Stopped only because the cellular link is gone; the backend restarts it when the module recovers.
    var awaitingAutoStart: Bool { status?.running == false && status?.autoStart == true }
    var result: String {
        switch status?.phase {
        case "reconnecting": return "正在重新注册蜂窝网络…"
        case "changed": return "已检测到新的公网 IP"
        case "unchanged": return "已自动重试，运营商仍分配了原 IP"
        case "new_segment": return "已换到新网段"
        case "segment_reused": return "未换到新网段：运营商只分配了最近用过的网段"
        case "stopped": return "已停止后续尝试，保留当前 IP"
        case "recovered_unverified": return "网络已恢复，未能可靠比较前后 IP"
        case "clean": return "已换到干净 IP"
        case "clean_failed": return "试了多次没换到干净 IP，保留最后一个"
        case "clean_unknown": return "欺诈值查询失败，保留当前 IP"
        case "failed": return "恢复未完成，请检查模块"
        default: return "尚未执行重连"
        }
    }
}

struct ProxyDashboard: View {
    @EnvironmentObject private var proxy: ProxyCenter
    @EnvironmentObject private var usage: UsageCenter
    @State private var confirmReconnect = false
    @State private var confirmSegment = false
    @State private var confirmClean = false
    @AppStorage("djonehub.segmentAvoidHours") private var segmentAvoidHours = 24
    @State private var confirmBinding = false
    @State private var renameModule = false
    @State private var moduleName = ""
    @State private var showCheckup = false
    private let accent = Color(red: 0.05, green: 0.48, blue: 0.39)
    private var disabled: Bool { proxy.busy || proxy.reconnecting || proxy.status == nil || proxy.unavailable }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("CELLULAR GATEWAY").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2).foregroundStyle(accent)
                        Text("蜂窝代理").font(.system(size: 26, weight: .bold, design: .rounded))
                        Text("宽带负责日常连接，SIM 负责指定应用的出口。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { showCheckup = true } label: { Label("一键体检", systemImage: "stethoscope") }
                        .buttonStyle(.borderedProminent).tint(accent)
                        .disabled(proxy.previewOnly)
                    Label(proxy.status?.running == true ? "监听中" : (proxy.awaitingAutoStart ? "等待恢复" : "已停止"),
                          systemImage: proxy.status?.running == true ? "circle.fill" : (proxy.awaitingAutoStart ? "clock.arrow.circlepath" : "circle"))
                        .font(.caption.weight(.semibold)).foregroundStyle(proxy.awaitingAutoStart ? Color.orange : accent)
                        .padding(10).background(accent.opacity(0.1), in: Capsule())
                }
                if proxy.fleetMode { modulePicker }
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(proxy.status?.publicIP.contains(":") == true ? "蜂窝公网 IPv6（无 IPv4 出口）" : "蜂窝公网 IPv4").font(.caption).foregroundStyle(.secondary)
                            Text(proxy.status?.publicIP.isEmpty == false ? proxy.status!.publicIP : "尚未检测")
                                .font(.system(size: 26, weight: .medium, design: .monospaced)).textSelection(.enabled)
                            if let visit = proxy.status?.history?.last, visit.ip == proxy.status?.publicIP,
                               let start = RFC3339Date.parse(visit.firstSeen) {
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    Label("已使用 " + Self.usageText(from: start, to: visitEnd(visit, now: context.date))
                                          + " · 自 " + start.formatted(date: .abbreviated, time: .shortened) + " 起",
                                          systemImage: "hourglass")
                                        .font(.callout.weight(.medium)).foregroundStyle(accent)
                                }
                            }
                            if let record = proxy.status?.ipRecord, proxy.status?.publicIP.isEmpty == false {
                                ipRecordLine(record)
                            }
                            if let network = usage.status?.network, network.registered {
                                roamingBadge(network)
                            }
                            Text(proxy.status?.location?.isEmpty == false ? proxy.status!.location! : "出口归属地：尚未获取")
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            if let isp = proxy.status?.isp, !isp.isEmpty { Text(isp).font(.caption).foregroundStyle(.secondary) }
                            if let ip = proxy.status?.publicIP, !ip.isEmpty,
                               let scored = proxy.status?.history?.last(where: { $0.ip == ip && ($0.fraudScore != nil || $0.ipqsScore != nil) }) {
                                fraudBadge(scored)
                            }
                            if let v6 = proxy.status?.publicIPv6, !v6.isEmpty, v6 != proxy.status?.publicIP, proxy.status?.running == true {
                                Text("IPv6 出口：" + v6).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                                    .help("只支持 IPv6 的网站会从这个地址访问；其余网站仍走上面的 IPv4 出口")
                            }
                            if let source = proxy.status?.ipSource, !source.isEmpty { Text("检测来源：" + source).font(.caption2).foregroundStyle(.secondary) }
                            if let checked = proxy.status?.checkedAt, let date = RFC3339Date.parse(checked) {
                                Text("检测时间：" + date.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                            }
                            if proxy.status?.locationError?.isEmpty == false { Text("归属地查询失败；IP 检测结果仍有效").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button("检测出口", systemImage: "arrow.up.right.circle") { Task { await proxy.act("probe") } }.disabled(disabled)
                    }
                    Divider()
                    HStack {
                        Label(proxy.selected?.address ?? proxy.status?.address ?? "127.0.0.1:10909", systemImage: "network").font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("复制 SOCKS5 地址", action: proxy.copyAddress)
                    }
                    HStack(spacing: 12) {
                        Button { Task { await proxy.act(proxy.status?.running == true ? "stop" : "start") } } label: {
                            Label(proxy.status?.running == true ? "停止代理" : "启动蜂窝代理", systemImage: proxy.status?.running == true ? "stop.fill" : "play.fill")
                                .frame(minWidth: 130)
                        }.buttonStyle(.borderedProminent).tint(accent).disabled(disabled)
                        Button("重连并尝试换 IP", systemImage: "arrow.triangle.2.circlepath") { confirmReconnect = true }.disabled(disabled)
                        Button("换干净 IP", systemImage: "checkmark.shield") { confirmClean = true }.disabled(disabled)
                            .help("换 IP 后自动查欺诈值，超过上限就继续换，最多 6 次；上限在 模块与网络 → IP 欺诈值 中设置")
                        Button("换到新网段", systemImage: "square.stack.3d.up") { confirmSegment = true }.disabled(disabled)
                            .help("反复开关射频，直到出口落在最近 \(segmentAvoidHours) 小时内没用过的 /24 网段，最多 4 次")
                        if proxy.busy || proxy.reconnecting { ProgressView().controlSize(.small) }
                    }
                    if let action = proxy.activeAction {
                        BusyBanner(title: action.title, started: action.started,
                                   hint: proxy.reconnecting ? "模块正在重新注册网络，通常 10–60 秒" : nil)
                    }
                    if let issue = proxy.status?.networkIssue {
                        NetworkIssueBanner(issue: issue)
                    }
                    if proxy.awaitingAutoStart {
                        Text("蜂窝网络中断，代理已暂停；模块恢复后会自动重新开启。点“启动蜂窝代理”可立即重试。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(18)
                .background(LinearGradient(colors: [accent.opacity(0.09), Color(nsColor: .controlBackgroundColor)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
                ProxyLinksPanel()
                FriendSharePanel()
                HStack(spacing: 12) {
                    metric("模块接口", proxy.status?.interface.isEmpty == false ? proxy.status!.interface : "等待识别")
                    metric("活动连接", "\(proxy.status?.connections ?? 0)")
                    if let card = usage.status?.currentCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("\(card.title)本期流量").font(.caption).foregroundStyle(.secondary)
                                if usage.status?.network?.roaming == true {
                                    Text("漫游").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                                }
                            }
                            UsageMeter(card: card)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                            .help("按 SIM 卡统计的全部蜂窝流量；套餐和每月开始日在 设置 → 流量统计 中设置")
                    } else {
                        metric("代理流量", ByteCountFormatter.string(fromByteCount: Int64(clamping: (proxy.status?.uploaded ?? 0) &+ (proxy.status?.downloaded ?? 0)), countStyle: .binary))
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("重连结果", systemImage: "arrow.clockwise.circle").font(.headline)
                        Spacer()
                        Picker("换网段时避开最近", selection: $segmentAvoidHours) {
                            ForEach([6, 12, 24, 48, 72], id: \.self) { Text("\($0) 小时").tag($0) }
                        }.fixedSize().font(.caption)
                    }
                    Text(proxy.result).foregroundStyle(.secondary)
                    if let note = proxy.status?.reconnectNote, !note.isEmpty, ["segment", "clean"].contains(proxy.status?.reconnectMode ?? "") {
                        Text(note).font(.callout).foregroundStyle(proxy.reconnecting ? Color.orange : Color.secondary)
                    }
                    if proxy.reconnecting && ["segment", "clean"].contains(proxy.status?.reconnectMode ?? "") {
                        Button("停止后续尝试") { Task { await proxy.act("stop_reconnect") } }
                            .help("当前这次开关射频完成后停止，保留拿到的 IP")
                    }
                    if let tried = proxy.status?.reconnectTried, tried.count > 1 || (["segment", "clean"].contains(proxy.status?.reconnectMode ?? "") && !tried.isEmpty) {
                        Text("本次拿到过：" + tried.joined(separator: " → ")).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let old = proxy.status?.previousIP, !old.isEmpty {
                        Text("上次出口  \(old)").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    if !proxy.reconnecting, let seconds = proxy.status?.reconnectSeconds, seconds > 0 {
                        let attempts = proxy.status?.reconnectAttempts ?? 0
                        Text("用时 \(String(format: "%.1f", seconds)) 秒" + (attempts > 1 ? " · 开关射频 \(attempts) 次" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if ["changed", "new_segment", "segment_reused", "stopped"].contains(proxy.status?.phase ?? ""), let ip = proxy.status?.publicIP, !ip.isEmpty {
                        let seen = (proxy.status?.history ?? []).dropLast().filter { $0.ip == ip }.count
                        Text(seen > 0 ? "这个 IP 以前用过 \(seen) 次" : "这个 IP 以前没用过")
                            .font(.caption).foregroundStyle(seen > 0 ? Color.orange : Color.secondary)
                    }
                    if let message = proxy.error, !message.isEmpty { Text(message).foregroundStyle(.red).textSelection(.enabled) }
                    if let message = proxy.status?.error, !message.isEmpty { Text(message).foregroundStyle(.orange).textSelection(.enabled) }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                historyView
                DisclosureGroup("连接方式与使用边界") {
                    VStack(alignment: .leading, spacing: 8) {
                    Text("01   在目标应用中配置 SOCKS5，并启用通过代理解析 DNS。")
                    Text("02   仅本机 · TCP。IPv4 优先；运营商提供 IPv6 时自动兜底（纯 IPv6 卡、只有 IPv6 的网站）。UDP / QUIC 与局域网共享暂不支持，指纹浏览器请把 WebRTC 设为替换或禁用。")
                    Text("03   模块断线后代理失败，不改走宽带；公网 IP 不保证独享或每次变化。")
                    Text("04   保持宽带为系统默认网络；本版本不自动修改系统网关。")
                    Text("05   DNS：只走蜂窝。国内卡为运营商 DNS 与 223.5.5.5 / 119.29.29.29 并行；境外卡只用运营商 DNS，避免 DNS 泄漏检测看到国内解析器；出口检测：myip.ipip.net / ip.3322.net / ddns.oray.com / ifconfig.me 并行；归属地：ipwho.is（会获知出口 IP）。位置为估算，非 GPS。")
                    }.font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                }
            }.padding(24)
        }
        .sheet(isPresented: $showCheckup) { CheckupSheet(api: proxy.api) }
        .alert("重连蜂窝网络？", isPresented: $confirmReconnect) {
            Button("取消", role: .cancel) {}
            Button("断开并重连", role: .destructive) { Task { await proxy.act("reconnect", confirm: true) } }
        } message: {
            Text("所选模块的代理连接将中断，短信与来电会暂时不可用；其他模块继续工作。IP 由运营商分配，不保证更换；拿到原 IP 时会自动再试一次；两次操作间隔至少 8 秒。")
        }
        .alert("换到干净 IP？", isPresented: $confirmClean) {
            Button("取消", role: .cancel) {}
            Button("开始", role: .destructive) { Task { await proxy.act("reconnect_clean", confirm: true) } }
        } message: {
            Text("每换一次就查一次新 IP 的欺诈值（填了 IPQS Key 时用 IPQS，否则用 Scamalytics），超过上限就继续换，最多 6 次，约 1–3 分钟。期间代理、短信和来电会中断。每次 IPQS 查询消耗 1 次额度。")
        }
        .alert("换到新网段？", isPresented: $confirmSegment) {
            Button("取消", role: .cancel) {}
            Button("开始", role: .destructive) { Task { await proxy.act("reconnect_segment", confirm: true, avoidHours: segmentAvoidHours) } }
        } message: {
            Text("将反复开关射频，直到出口 IP 落在最近 \(segmentAvoidHours) 小时内没用过的 /24 网段，最多 4 次（约 1 分钟）。期间代理、短信和来电会中断。网段由运营商分配，试满 4 次仍可能换不到；可随时停止后续尝试。")
        }
    }
    private var modulePicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模块与独立出口").font(.headline)
                Spacer()
                Text("\(proxy.runningCount) 个代理运行中").font(.caption).foregroundStyle(.secondary)
            }
            if proxy.modules.isEmpty {
                Text("尚未接入模块。接入后自动识别，每台模块分配独立端口；原有绑定会保留。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                ForEach(proxy.modules) { module in
                    Button { proxy.select(module.id) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(module.name).font(.headline)
                                Spacer()
                                Circle().fill(module.proxy?.running == true ? Color.green : Color.gray).frame(width: 7, height: 7)
                            }
                            Text(module.address).font(.system(.caption, design: .monospaced))
                            Text(!module.connected ? "未连接 · 端口保留" : (module.needsConfirmation ? "需确认设备绑定" : (module.proxy?.networkIssue?.title ?? (module.proxy?.publicIP.isEmpty == false ? module.proxy!.publicIP : "已连接 · 等待出口检测"))))
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(accent.opacity(proxy.selectedID == module.id ? 0.13 : 0.03), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(accent.opacity(proxy.selectedID == module.id ? 0.65 : 0.15)))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).modifier(SidebarFocusAppearance())
                }
            }
            if let module = proxy.selected {
                HStack {
                    Text(module.identity).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("重命名") { moduleName = module.name; renameModule = true }.disabled(proxy.previewOnly)
                    if module.needsConfirmation {
                        Button("确认设备绑定") { confirmBinding = true }.disabled(proxy.previewOnly)
                    }
                }
            }
            Text("每个端口固定绑定一个模块。模块断开时停止对应代理。拨号、短信、频段、流量、呼叫转移等页面都针对左上角选中的模块；来电和短信提醒覆盖全部模块。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .alert("确认这个 USB 设备？", isPresented: $confirmBinding) {
                Button("取消", role: .cancel) {}
                Button("确认绑定") { Task { await proxy.confirmSelected() } }
            } message: {
                Text("将当前设备绑定到 \(proxy.selected?.name ?? "模块") 的 \(proxy.selected?.address ?? "")。没有唯一序列号的设备重插后需要再次确认，避免使用错误 SIM。")
            }
            .alert("重命名模块", isPresented: $renameModule) {
                TextField("模块名称", text: $moduleName)
                Button("取消", role: .cancel) {}
                Button("保存") { Task { await proxy.renameSelected(moduleName) } }
            }
    }
    /// The /24 segment ("a.b.c") that risk platforms commonly treat as one source.
    static func segment(of ip: String) -> String {
        ip.split(separator: ".").prefix(3).joined(separator: ".")
    }
    private func historyTime(_ value: String) -> String {
        RFC3339Date.parse(value)?.formatted(date: .abbreviated, time: .shortened) ?? value
    }
    /// The current IP is still in use while the proxy runs; older visits end at their last successful check.
    private func visitEnd(_ visit: ProxyIPVisit, now: Date) -> Date {
        let last = RFC3339Date.parse(visit.lastSeen) ?? now
        let current = proxy.status?.running == true && visit.ip == proxy.status?.publicIP && proxy.status?.history?.last?.firstSeen == visit.firstSeen
        return current ? max(now, last) : last
    }
    /// Whether this exit IP was used before, how often and when; the full list on hover.
    @ViewBuilder private func ipRecordLine(_ record: IPRecord) -> some View {
        if record.uses == 0 {
            Label("第一次用这个 IP", systemImage: "sparkles")
                .font(.callout.weight(.semibold)).foregroundStyle(accent)
                .help("本机所有模块的记录里，这个 IP 以前从没用过")
        } else {
            let uses = record.recent ?? []
            let last = uses.first.flatMap { RFC3339Date.parse($0.start) }
            HStack(spacing: 6) {
                Label("以前用过 \(record.uses) 次", systemImage: "clock.arrow.circlepath")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                if let last {
                    Text("· 上次 " + Self.agoText(last) + "（" + last.formatted(date: .abbreviated, time: .shortened) + "）")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let first = record.first.flatMap({ RFC3339Date.parse($0) }), record.uses > 1 {
                    Text("· 首次 " + first.formatted(date: .abbreviated, time: .omitted)).font(.callout).foregroundStyle(.secondary)
                }
            }
            .help(uses.prefix(10).map(ipUseText).joined(separator: "\n")
                  + (record.uses > uses.count ? "\n…更早还有 \(record.uses - uses.count) 次" : ""))
        }
    }
    private func ipUseText(_ use: IPRecord.Use) -> String {
        var text = use.start
        if let start = RFC3339Date.parse(use.start) {
            text = start.formatted(date: .abbreviated, time: .shortened)
            if let end = RFC3339Date.parse(use.end) { text += "，用了 " + Self.usageText(from: start, to: end) }
        }
        let who = [use.module, use.card].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return who.isEmpty ? text : text + "（" + who + "）"
    }
    static func agoText(_ date: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
        switch minutes {
        case ..<60: return "\(max(minutes, 1)) 分钟前"
        case ..<1440: return "\(minutes / 60) 小时前"
        default: return "\(minutes / 1440) 天前"
        }
    }
    private func roamingBadge(_ network: UsageNetwork) -> some View {
        HStack(spacing: 8) {
            Text(network.roaming ? "漫游流量" : "本地流量")
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(network.roaming ? Color.orange : accent, in: Capsule())
            Text(network.detail).font(.callout).foregroundStyle(.secondary)
        }
        .help(network.roaming
              ? "这张卡正在漫游，流量按卡所属运营商的漫游资费计费"
              : "这张卡在本地网络上，不是漫游流量")
    }

    static func usageText(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start) / 60))
        switch minutes {
        case 0: return "不到 1 分钟"
        case ..<60: return "\(minutes) 分钟"
        case ..<1440: return "\(minutes / 60) 小时" + (minutes % 60 > 0 ? " \(minutes % 60) 分" : "")
        default: return "\(minutes / 1440) 天" + ((minutes % 1440) / 60 > 0 ? " \((minutes % 1440) / 60) 小时" : "")
        }
    }
    private var historyView: some View {
        let visits = proxy.status?.history ?? []
        let currentIP = proxy.status?.publicIP ?? ""
        let previousVisits = visits.dropLast().filter { $0.ip == currentIP }.count
        let segmentCounts = Dictionary(visits.map { (Self.segment(of: $0.ip), 1) }, uniquingKeysWith: +)
        // O(N) precomputation of indices whose IP appeared earlier (replaces O(N^2) prefix scan).
        var seenIPs = Set<String>()
        var repeatedOffsets = Set<Int>()
        for (idx, visit) in visits.enumerated() {
            if !seenIPs.insert(visit.ip).inserted {
                repeatedOffsets.insert(idx)
            }
        }
        let isRunning = proxy.status?.running == true
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("IP 使用历史", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Text("本机保存 · 最近 500 段记录").font(.caption).foregroundStyle(.secondary)
            }
            if !currentIP.isEmpty && visits.last?.ip == currentIP {
                Text(previousVisits > 0 ? "当前 IP 曾出现过 \(previousVisits) 段记录" : "当前 IP 在保留记录中首次出现")
                    .font(.callout).foregroundStyle(previousVisits > 0 ? Color.orange : Color.secondary)
            }
            if let error = proxy.status?.historyError, !error.isEmpty {
                Text("历史记录读取或保存失败：" + error).font(.caption).foregroundStyle(.orange)
            }
            if visits.isEmpty {
                Text("成功检测蜂窝出口后自动记录；连续检测到相同 IP 会合并。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(visits.enumerated().reversed()), id: \.offset) { entry in
                            let visit = entry.element
                            let isLatest = entry.offset == visits.count - 1
                            let isActiveRow = isRunning && isLatest && visit.ip == currentIP
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(visit.ip).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                    if isLatest { Text("最近").font(.caption).foregroundStyle(accent) }
                                    Spacer()
                                    if let start = RFC3339Date.parse(visit.firstSeen) {
                                        if isActiveRow {
                                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                                Text("用了 " + Self.usageText(from: start, to: visitEnd(visit, now: context.date)))
                                                    .font(.caption.weight(.medium)).foregroundStyle(accent)
                                            }
                                        } else {
                                            let end = RFC3339Date.parse(visit.lastSeen) ?? start
                                            Text("用了 " + Self.usageText(from: start, to: end))
                                                .font(.caption.weight(.medium)).foregroundStyle(accent)
                                        }
                                    }
                                    if repeatedOffsets.contains(entry.offset) {
                                        Text("再次出现").font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                if visit.fraudScore != nil || visit.ipqsScore != nil {
                                    fraudBadge(visit)
                                } else {
                                    Text("欺诈值：查询中…").font(.caption).foregroundStyle(.secondary)
                                }
                                let segment = Self.segment(of: visit.ip)
                                let segmentUses = segmentCounts[segment] ?? 1
                                Text("网段 \(segment).x" + (segmentUses > 1 ? " · 记录中共 \(segmentUses) 个 IP" : ""))
                                    .font(.caption).foregroundStyle(segmentUses > 1 ? Color.orange : Color.secondary)
                                Text([visit.location, visit.isp].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(historyTime(visit.firstSeen) + " — " + historyTime(visit.lastSeen))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    }
                }.frame(height: min(CGFloat(visits.count) * 125, 375))
                Text("时间为成功检测到该 IP 的范围；代理运行时每 5 分钟自动复查一次出口，当前 IP 的用时实时累计。停止代理后记录仍保留。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(18).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
    }
    /// 欺诈值标签：Scamalytics 按其风险等级着色；填了 IPQS API Key 时再并排显示 IPQS 分数与命中的标记。
    private func fraudBadge(_ visit: ProxyIPVisit) -> some View {
        HStack(spacing: 10) {
            if let score = visit.fraudScore {
                let (label, color): (String, Color) = switch visit.fraudRisk ?? "" {
                case "very high": ("极高风险", .red)
                case "high": ("高风险", .red)
                case "medium": ("中风险", .orange)
                case "low": ("低风险", .green)
                default: (score >= 75 ? "高风险" : score >= 35 ? "中风险" : "低风险", score >= 75 ? .red : score >= 35 ? .orange : .green)
                }
                scoreChip("Scamalytics \(score)", label, color)
                    .help("Scamalytics 欺诈分数（0~100，越低越干净），经宽带查询，不花蜂窝流量；当前 IP 每 12 小时刷新一次")
            }
            if let score = visit.ipqsScore {
                let (label, color): (String, Color) = score >= 85 ? ("高风险", .red) : score >= 75 ? ("可疑", .orange) : ("干净", .green)
                let flags = (visit.ipqsFlags ?? []).map(Self.ipqsFlagName).joined(separator: "·")
                scoreChip("IPQS \(score)", flags.isEmpty ? label : label + " · " + flags, color)
                    .help("IPQualityScore 欺诈分数（0~100；75 以上可疑，85 以上高风险），使用你在设置里填的 API Key 查询；当前 IP 每 24 小时刷新一次")
            }
        }
    }

    private func scoreChip(_ title: String, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(color)
        }
    }

    static func ipqsFlagName(_ flag: String) -> String {
        switch flag {
        case "proxy": "代理"
        case "vpn": "VPN"
        case "tor": "Tor"
        case "recent_abuse": "近期滥用"
        case "bot": "机器人流量"
        default: flag
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title3, design: .monospaced).weight(.semibold))
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
}
