import SwiftUI
import AppKit

// MARK: - 模块（状态 / 网络 / 定位 / eSIM / AT 调试）——已并入「设置」

struct MoreView: View {
    @EnvironmentObject private var calls: CallCenter

    private struct MessageNotice: Equatable {
        let id = UUID()
        let text: String
        let isFailure: Bool
    }

    private struct SwitchNotice: Equatable {
        let id = UUID()
        let text: String
        let ok: Bool
    }

    @State private var policy: CellularPolicyStatus?
    @State private var usbProfile: USBProfileStatus?
    @State private var esim: ESIMOverview?
    @State private var esimHealth: ESIMHealth?
    @State private var esimNotes: [String: ESIMNote] = [:]
    @State private var esimNumbers: [String: String] = [:]
    @State private var probeResult: ESIMPhonebookProbe?
    @State private var probeBusy = false
    @State private var renameProfile: ESIMProfile?
    @State private var editNoteProfile: ESIMProfile?
    @State private var deleteProfile: ESIMProfile?
    @State private var showDownload = false
    @State private var networkDiag: NetworkDiagnostic?
    @State private var networkDiagExpanded = false
    @State private var networkDiagBusy = false
    @State private var atCommand = "AT+CSQ"
    @State private var atResponse = ""
    @State private var atBusy = false
    @State private var messageNotice: MessageNotice?
    @State private var busy = false
    @State private var showMobileProfileConfirm = false
    // Progress of an eSIM switch, shown inside the eSIM section.
    @State private var switchingTo: ESIMProfile?
    @State private var switchStage = ""
    @State private var switchStarted: Date?
    @State private var switchResult: SwitchNotice?
    // Which card the eSIM section manages: the module's or a USB reader's.
    @State private var readers: [CardReader] = []
    @State private var useReader = false
    @State private var readerError: String?
    @State private var showMacProfileConfirm = false
    @State private var esimLoadStarted = Date()
    @State private var esimError: String?
    @State private var esimReloadTask: Task<Void, Never>?
    @State private var switchTask: Task<Void, Never>?

    private var profiles: [ESIMProfile] {
        esim?.profiles?.flatMap { $0.profiles ?? [] } ?? []
    }

    private var eidRows: [ESIMEID] {
        esim?.chipInfo?.eids ?? []
    }

    private var esimActionsUnavailable: Bool {
        busy || switchingTo != nil || (!useReader && esim?.offline != nil)
    }

    private var esimCardType: String {
        if useReader {
            if let readerError { return readerError }
            if esim == nil { return L10n.t("查询中…") }
            return L10n.t("读卡器里的 eSIM 卡")
        }
        if let message = esim?.message { return message }
        if let name = esim?.chipInfo?.skuName { return name }
        return L10n.t("查询中…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let notice = messageNotice, !notice.text.isEmpty {
                Text(notice.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
            }

            MoreSectionTitle(L10n.t("网络"))
            VStack(spacing: 0) {
                SettingToggleRow(
                    title: L10n.t("允许 4G 上网"),
                    subtitle: L10n.t("关闭后强制禁止 Mac 使用 4G；短信和来电监控不受影响"),
                    isOn: cellularBinding
                )
                Divider().padding(.leading, 14)
                GPSPanel()
                Divider().padding(.leading, 14)
                HStack(spacing: 8) {
                    MoreActionButton(title: L10n.t("检查 4G 出口")) {
                        do {
                            runCheck(try await calls.apiClient.check4GRoute())
                        } catch {
                            postMessage(error.localizedDescription, failure: true)
                        }
                    }
                    MoreActionButton(title: L10n.t("检查代理出口")) {
                        do {
                            runCheck(try await calls.apiClient.checkProxyRoute())
                        } catch {
                            postMessage(error.localizedDescription, failure: true)
                        }
                    }
                    MoreActionButton(title: L10n.t("重启模块"), destructive: true) {
                        await reboot()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider().padding(.leading, 14)
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        networkDiagExpanded.toggle()
                        if networkDiagExpanded && networkDiag == nil {
                            Task { await loadNetworkDiagnostic() }
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "network")
                            .font(.body)
                            .foregroundStyle(Color.accentColor)
                        Text(L10n.t("网络端口诊断"))
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        if networkDiagBusy {
                            ProgressView().controlSize(.small)
                        }
                        Image(systemName: networkDiagExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if networkDiagExpanded {
                    Divider().padding(.leading, 14)
                    if let diag = networkDiag {
                        diagnosticRows(diag)
                    } else if networkDiagBusy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.t("正在读取网络诊断…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
            .modifier(PhoneCard())

            MoreSectionTitle("流量统计")
            UsagePanel()
                .modifier(PhoneCard())

            MoreSectionTitle("IP 欺诈值")
            FraudScoreSettingsPanel()
                .modifier(PhoneCard())

            MoreSectionTitle("频段优化")
            BandOptimizerPanel()
                .modifier(PhoneCard())

            MoreSectionTitle("连接模式")
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: usbProfile?.mode == "mobile" ? "iphone.gen3" : "macbook")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(usbProfile?.mode == "mobile" ? Color.accentColor : .secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(usbProfile?.mode == "mobile" ? "iPhone / iPad 模式" : "Mac 完整模式")
                            .font(.system(size: 13, weight: .medium))
                        Text(usbProfile?.mode == "mobile" ? "已关闭 USB 音频；拔插到移动设备后仅提供上网与短信" : "上网、短信与通话音频均可用")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button(usbProfile?.mode == "mobile" ? "恢复 Mac" : "iPhone / iPad") {
                        if usbProfile?.mode == "mobile" { showMacProfileConfirm = true }
                        else { showMobileProfileConfirm = true }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(busy || usbProfile == nil)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .modifier(PhoneCard())

            MoreSectionTitle(L10n.t("eSIM / 卡片"))
            VStack(spacing: 0) {
                if !readers.isEmpty {
                    cardSourcePicker
                    Divider().padding(.leading, 12)
                }
                switchBanner
                if !useReader, let issue = esimHealth?.networkIssue {
                    NetworkIssueBanner(issue: issue).padding([.horizontal, .top], 10)
                }
                if !useReader, let capability = esimHealth?.capability {
                    CardCapabilityBanner(capability: capability).padding([.horizontal, .top], 10)
                }
                if !useReader, let offline = esim?.offline {
                    esimProblem(offline)
                } else if !useReader, esim == nil, let esimError {
                    esimProblem(L10n.t("读不到卡片信息：") + esimError)
                } else if esim == nil && !(useReader && readerError != nil) {
                    BusyBanner(title: L10n.t("正在读取卡片信息"), started: esimLoadStarted,
                               hint: L10n.t("第一次读卡要逐个读出卡里的号码，约 10–60 秒；读过之后再打开会立即显示。"))
                        .padding([.horizontal, .top], 10)
                } else if esim?.refreshing == true {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("先显示上次读到的信息，正在重新读卡核对…"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.top, 10)
                }
                MoreInfoRow(label: L10n.t("卡片类型"), value: esimCardType)
                if let firmware = esim?.chipInfo?.firmware, !firmware.isEmpty {
                    Divider().padding(.leading, 12)
                    MoreInfoRow(label: L10n.t("固件"), value: firmware)
                }
                if let serial = esim?.chipInfo?.serialNumber, !serial.isEmpty {
                    Divider().padding(.leading, 12)
                    MoreInfoRow(label: L10n.t("序列号"), value: serial)
                }
                ForEach(eidRows) { eid in
                    Divider().padding(.leading, 12)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(L10n.t("EID"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(eid.eid ?? "--")
                                .font(.footnote.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        if let detail = eidDetail(eid) {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                if !useReader, let health = esimHealth {
                    if let message = health.message, health.activeProfile == nil {
                        Divider().padding(.leading, 12)
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    } else if health.activeProfile != nil || health.moduleICCID != nil {
                        Divider().padding(.leading, 12)
                        MoreInfoRow(label: L10n.t("当前启用"), value: health.activeProfile?.displayName ?? "--")
                    Divider().padding(.leading, 12)
                    MoreInfoRow(
                        label: L10n.t("模块实际卡"),
                        value: Self.maskIdentifier(health.moduleICCID) ?? "--",
                        detail: health.imsi.map { "IMSI \($0)" }
                    )
                    Divider().padding(.leading, 12)
                    MoreInfoRow(
                        label: L10n.t("蜂窝注册"),
                        value: {
                            let parts = [OperatorName.display(health.operatorName), health.networkMode, health.registration]
                                .compactMap { $0 }.filter { !$0.isEmpty }
                            return parts.isEmpty ? "--" : parts.joined(separator: " · ")
                        }(),
                        detail: health.registered == true ? nil : L10n.t("等待网络注册")
                    )
                        Divider().padding(.leading, 12)
                        MoreInfoRow(
                            label: L10n.t("信号"),
                            value: health.signalDBM.map { "\($0) dBm" } ?? "--",
                            detail: health.registered == true ? L10n.t("模块已接管当前 Profile") : nil
                        )
                    }
                }
                if !profiles.isEmpty {
                    ForEach(profiles) { profile in
                        Divider().padding(.leading, 12)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(profile.name ?? L10n.t("未命名 Profile"))
                                        .font(.footnote.weight(.medium))
                                    if let number = cardNumber(profile.iccid) {
                                        Label(number, systemImage: "phone.fill")
                                            .font(.caption.monospacedDigit())
                                            .textSelection(.enabled)
                                    } else {
                                        Button {
                                            editNoteProfile = profile
                                        } label: {
                                            Text(L10n.t("号码未知 · 填写号码"))
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.link)
                                    }
                                    Text(profile.iccid ?? "")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let capability = esim?.capability(for: profile.iccid) {
                                    CardCapabilityBadge(capability: capability)
                                }
                                if profile.enabled {
                                    Text(L10n.t("使用中"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            HStack(spacing: 8) {
                                if switchingTo?.id == profile.id {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text(L10n.t("切换中…")).font(.caption).foregroundStyle(.secondary)
                                    }
                                } else if !profile.enabled {
                                    Button {
                                        startSwitchProfile(profile)
                                    } label: {
                                        Text(L10n.t("切换"))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.7)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(esimActionsUnavailable)
                                }
                                Button {
                                    renameProfile = profile
                                } label: {
                                    Text(L10n.t("重命名"))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(esimActionsUnavailable)
                                Button {
                                    editNoteProfile = profile
                                } label: {
                                    Text(L10n.t("模块资料"))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    deleteProfile = profile
                                } label: {
                                    Text(L10n.t("删除"))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(profile.enabled || esimActionsUnavailable)
                                Spacer()
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    }
                }
                Divider().padding(.leading, 14)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        MoreActionButton(title: L10n.t("通讯录检测")) {
                            await probePhonebook()
                        }
                        .frame(maxWidth: 130)
                        .disabled(esimActionsUnavailable)
                        MoreActionButton(title: L10n.t("下载新 Profile")) {
                            showDownload = true
                        }
                        .frame(maxWidth: 150)
                        .disabled(esimActionsUnavailable)
                        Spacer()
                    }
                    if probeBusy {
                        Text(L10n.t("正在检测卡内通讯录能力，不会写入联系人…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let probe = probeResult {
                        VStack(alignment: .leading, spacing: 4) {
                            probeRow(L10n.t("SIM 通讯录"), probe.storageSupported, L10n.t("支持 SM 卡内存储"), L10n.t("未发现 SM 卡内存储"))
                            probeRow(L10n.t("当前卡片"), probe.storageSelected, L10n.t("已安全选中 SM 存储"), L10n.t("无法选中 SM 存储"))
                            probeRow(L10n.t("读取能力"), probe.readSupported, L10n.t("模块支持读取卡内联系人"), L10n.t("模块未确认读取命令"))
                            probeRow(L10n.t("写入接口"), probe.writeSupported, L10n.t("模块声明支持写入接口"), L10n.t("模块未确认写入命令"))
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .modifier(PhoneCard())
            .sheet(item: $renameProfile) { profile in
                ESIMProfileRenameSheet(profile: profile) { name in
                    Task {
                        Toast.shared.show(L10n.t("正在修改名称…"), .progress)
                        do {
                            try await calls.apiClient.renameESIMProfile(iccid: profile.iccid ?? "", name: name, reader: useReader)
                            postMessage(L10n.t("Profile 名称已修改"), failure: false)
                            startReloadESIM()
                        } catch {
                            postMessage(error.localizedDescription, failure: true)
                        }
                    }
                }
            }
            .sheet(item: $editNoteProfile) { profile in
                ESIMProfileNoteSheet(profile: profile, note: esimNotes[profile.iccid ?? ""], knownNumber: cardNumber(profile.iccid)) { label, phone, tags in
                    Task {
                        do {
                            try await calls.apiClient.saveESIMNote(iccid: profile.iccid ?? "", label: label, phone: phone, tags: tags)
                            postMessage(L10n.t("模块资料已保存"), failure: false)
                            await reloadNotes()
                        } catch {
                            postMessage(error.localizedDescription, failure: true)
                        }
                    }
                }
            }
            .alert(L10n.t("确认删除 Profile？"), isPresented: deleteConfirmBinding) {
                Button(L10n.t("删除"), role: .destructive) {
                    if let profile = deleteProfile {
                        Task {
                            Toast.shared.show(L10n.t("正在删除 ") + profile.displayName + "…", .progress)
                            do {
                                try await calls.apiClient.deleteESIMProfile(iccid: profile.iccid ?? "", reader: useReader)
                                postMessage(L10n.t("Profile 已删除"), failure: false)
                                startReloadESIM()
                            } catch {
                                postMessage(error.localizedDescription, failure: true)
                            }
                        }
                    }
                    deleteProfile = nil
                }
                Button(L10n.t("取消"), role: .cancel) {
                    deleteProfile = nil
                }
            } message: {
                Text(L10n.t("删除不可恢复，确定删除当前 Profile 吗？"))
            }
            .sheet(isPresented: $showDownload) {
                ESIMDownloadSheet { smdp, matchingID, confirmationCode, imei, aid in
                    let result = try await calls.apiClient.downloadESIMProfile(
                        smdp: smdp, matchingID: matchingID,
                        confirmationCode: confirmationCode, imei: imei, aid: aid, reader: useReader
                    )
                    let done = result.message ?? L10n.t("Profile 下载完成")
                    postSwitchResult(done + (useReader ? L10n.t("（写在读卡器里的卡上）") : ""), ok: true)
                    startReloadESIM()
                    return done
                }
            }

            MoreSectionTitle(L10n.t("AT 调试"))
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField(L10n.t("AT 指令"), text: $atCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.body)
                        .onSubmit { Task { await runAT() } }
                    Button {
                        Task { await runAT() }
                    } label: {
                        HStack(spacing: 6) {
                            if atBusy { ProgressView().controlSize(.small) }
                            Text(atBusy ? L10n.t("等待回复…") : L10n.t("发送"))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(atBusy || atCommand.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                if !atResponse.isEmpty {
                    Divider()
                    Text(atResponse)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
            .modifier(PhoneCard())
        }
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            await refreshAll()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                // 轻量状态（4G 策略开关）自动刷新，与网页端/后台变更保持同步
                if let p = try? await calls.apiClient.cellularPolicy() {
                    policy = p
                }
                // Keeps registration and the network diagnosis current.
                if !useReader, switchingTo == nil, let h = try? await calls.apiClient.esimHealth() {
                    esimHealth = h
                }
            }
        }
        .onDisappear {
            esimReloadTask?.cancel()
            esimReloadTask = nil
            switchTask?.cancel()
            switchTask = nil
        }
        .confirmationDialog("切换到 iPhone / iPad 模式？", isPresented: $showMobileProfileConfirm, titleVisibility: .visible) {
            Button("关闭 USB 音频并保存") { Task { await applyUSBProfile("mobile") } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模块会保留上网和短信接口，但不再暴露 USB 音频。设置保存后直接拔出并连接 iPhone 或 iPad 即可。")
        }
        .confirmationDialog("恢复 Mac 完整模式？", isPresented: $showMacProfileConfirm, titleVisibility: .visible) {
            Button("恢复并重新连接") { Task { await applyUSBProfile("mac") } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模块将恢复 USB 音频并重新连接。完成后可继续使用通话功能。")
        }
    }

    private func postMessage(_ text: String, failure: Bool? = nil) {
        let isFailure = failure ?? Self.looksLikeFailure(text)
        messageNotice = MessageNotice(text: text, isFailure: isFailure)
        Toast.shared.show(text, isFailure ? .failure : .success)
    }

    private func postSwitchResult(_ text: String, ok: Bool) {
        switchResult = SwitchNotice(text: text, ok: ok)
        Toast.shared.show(text, ok ? .success : .failure)
    }

    private var cellularBinding: Binding<Bool> {
        Binding(
            get: { policy?.forceOff != true },
            set: { allow in
                busy = true
                Task {
                    do {
                        policy = try await calls.apiClient.setCellularPolicy(forceOff: !allow)
                        postMessage(allow ? L10n.t("已允许 4G 上网") : L10n.t("已禁止 4G 上网"), failure: false)
                    } catch {
                        postMessage(error.localizedDescription, failure: true)
                    }
                    busy = false
                }
            }
        )
    }

    private func refreshAll() async {
        busy = true
        defer { busy = false }
        async let p: CellularPolicyStatus? = try? calls.apiClient.cellularPolicy()
        async let u: USBProfileStatus? = try? calls.apiClient.usbProfile()
        async let r: [CardReader]? = try? calls.apiClient.cardReaders()
        async let h: ESIMHealth? = try? calls.apiClient.esimHealth()
        async let n: ESIMNotesResponse? = try? calls.apiClient.esimNotesResponse()
        policy = await p
        usbProfile = await u
        readers = await r ?? []
        if readers.isEmpty { useReader = false }
        esimHealth = await h
        startReloadESIM()
        let notes = await n
        esimNotes = notes?.notes ?? [:]
        esimNumbers = notes?.numbers ?? [:]
    }

    private func reloadNotes() async {
        guard let notes = try? await calls.apiClient.esimNotesResponse() else { return }
        esimNotes = notes.notes
        esimNumbers = notes.numbers ?? [:]
    }

    /// The card's own number, if the SIM has it or it was typed in 模块资料.
    private func cardNumber(_ iccid: String?) -> String? {
        guard let iccid else { return nil }
        var key = iccid
        while key.last == "F" || key.last == "f" { key.removeLast() }
        let number = esimNumbers[key] ?? ""
        return number.isEmpty ? nil : number
    }

    private func applyUSBProfile(_ mode: String) async {
        Toast.shared.show(mode == "mobile" ? "正在保存 iPhone / iPad 模式…" : "正在恢复 Mac 完整模式…", .progress)
        busy = true
        defer { busy = false }
        do {
            usbProfile = try await calls.apiClient.setUSBProfile(mode)
            postMessage(usbProfile?.message ?? (mode == "mobile" ? "已保存 iPhone / iPad 模式" : "正在恢复 Mac 完整模式"), failure: false)
        } catch {
            postMessage(error.localizedDescription, failure: true)
        }
    }

    private func runCheck(_ result: NetworkCheckResult) {
        var text = result.summary ?? (result.ok ? L10n.t("检查通过") : L10n.t("检查未通过"))
        if let detail = result.detail, !detail.isEmpty {
            text += "（\(detail)）"
        }
        postMessage(text, failure: !result.ok)
    }

    private func reboot() async {
        Toast.shared.show(L10n.t("正在重启模块…"), .progress)
        do {
            try await calls.apiClient.rebootModule()
            postMessage(L10n.t("已发送模块重启指令"), failure: false)
        } catch {
            postMessage(error.localizedDescription, failure: true)
        }
    }

    private func runAT() async {
        atBusy = true
        defer { atBusy = false }
        do {
            let result = try await calls.apiClient.executeAT(atCommand)
            atResponse = result.response
        } catch {
            atResponse = error.localizedDescription
        }
    }

    @ViewBuilder
    private var switchBanner: some View {
        if let target = switchingTo {
            HStack(alignment: .top, spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("正在切换到 ") + target.displayName).font(.footnote.weight(.semibold))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(switchStage + " · \(Int(context.date.timeIntervalSince(switchStarted ?? context.date))) 秒")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 10)
        } else if let result = switchResult {
            HStack(spacing: 8) {
                Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(result.ok ? Color.green : Color.orange)
                Text(result.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { switchResult = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(12)
            .background((result.ok ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 10)
        }
    }

    private var cardSourcePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(L10n.t("管理哪张卡"), selection: $useReader) {
                Text(L10n.t("模块里的卡")).tag(false)
                Text(L10n.t("读卡器里的卡")).tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(switchingTo != nil)
            if useReader, let reader = readers.first(where: \.cardPresent) ?? readers.first {
                Text(reader.name + (reader.cardPresent ? L10n.t(" · 已插卡") : L10n.t(" · 没有卡")) + L10n.t("。读卡器里的卡不联网，适合先把号码写好再插进模块。"))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onChange(of: useReader) { _ in
            esim = nil
            switchResult = nil
            startReloadESIM()
        }
    }

    private func startReloadESIM() {
        esimReloadTask?.cancel()
        let readerMode = useReader
        esimReloadTask = Task {
            await reloadESIM(readerMode: readerMode)
        }
    }

    /// Reloads the eSIM overview of the card being managed.
    private func reloadESIM(readerMode: Bool) async {
        if readerMode {
            if let found = try? await calls.apiClient.cardReaders(), !Task.isCancelled {
                readers = found
            }
            guard !Task.isCancelled, useReader == readerMode else { return }
            do {
                let loaded = try await calls.apiClient.esimOverview(reader: true)
                guard !Task.isCancelled, useReader == readerMode else { return }
                esim = loaded
                readerError = nil
            } catch {
                guard !Task.isCancelled, useReader == readerMode else { return }
                esim = nil
                readerError = error.localizedDescription
            }
        } else {
            esimLoadStarted = Date()
            esimError = nil
            await loadESIMOnce(expectedReaderMode: readerMode)
            // While the module or its backend is restarting: show why, keep retrying (up to 10 minutes).
            var tries = 0
            while esim == nil || esim?.offline != nil, tries < 200, !Task.isCancelled, useReader == readerMode {
                tries += 1
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, useReader == readerMode else { return }
                await loadESIMOnce(expectedReaderMode: readerMode)
            }
            // A saved copy was shown: poll until the card has been read again.
            tries = 0
            while esim?.refreshing == true, tries < 40, !Task.isCancelled, useReader == readerMode {
                tries += 1
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, useReader == readerMode else { return }
                if let fresh = try? await calls.apiClient.esimOverview(), !Task.isCancelled, useReader == readerMode {
                    esim = fresh
                }
            }
        }
    }

    private func loadESIMOnce(expectedReaderMode: Bool) async {
        do {
            let loaded = try await calls.apiClient.esimOverview()
            guard !Task.isCancelled, useReader == expectedReaderMode else { return }
            esim = loaded
            esimError = nil
        } catch {
            guard !Task.isCancelled, useReader == expectedReaderMode else { return }
            if esim?.offline == nil { esim = nil }
            esimError = error.localizedDescription
        }
    }

    private func esimProblem(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.callout)
                Text(L10n.t("正在自动重试，恢复后立即显示最新信息。")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ProgressView().controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding([.horizontal, .top], 10)
    }

    private static func looksLikeFailure(_ text: String) -> Bool {
        ["失败", "错误", "无法", "不可用", "超时", "未通过", "error", "Error", "请", "没"].contains { text.contains($0) }
    }

    private static func sameICCID(_ a: String?, _ b: String?) -> Bool {
        let trim = { (s: String?) in (s ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "Ff ")) }
        return !trim(a).isEmpty && trim(a) == trim(b)
    }

    private func startSwitchProfile(_ profile: ESIMProfile) {
        switchTask?.cancel()
        switchTask = Task {
            await switchProfile(profile)
        }
    }

    /// Switches the card, then follows the module restart until the new
    /// Profile is registered, so the user sees every stage.
    private func switchProfile(_ profile: ESIMProfile) async {
        guard let iccid = profile.iccid else { return }
        let readerMode = useReader
        switchingTo = profile
        switchResult = nil
        switchStarted = Date()
        switchStage = L10n.t("正在给卡发送切换指令（约 10–60 秒）")
        Toast.shared.show(L10n.t("正在切换到 ") + profile.displayName + "…", .progress)
        defer { switchingTo = nil }
        if readerMode {
            // The reader card is offline: the switch is done once the card says so.
            do {
                _ = try await calls.apiClient.switchESIM(iccid: iccid, reader: true)
                guard !Task.isCancelled else { Toast.shared.dismiss(); return }
                await reloadESIM(readerMode: true)
                let seconds = Int(Date().timeIntervalSince(switchStarted ?? Date()))
                postSwitchResult(
                    L10n.t("读卡器里的卡已启用 ") + profile.displayName + L10n.f("，用时 %@ 秒。插进模块后就用这个号码。", String(seconds)),
                    ok: true
                )
            } catch {
                guard !Task.isCancelled else { Toast.shared.dismiss(); return }
                postSwitchResult(L10n.t("切换失败：") + error.localizedDescription, ok: false)
            }
            return
        }
        do {
            _ = try await calls.apiClient.switchESIM(iccid: iccid)
        } catch let error as URLError where error.code == .timedOut {
            // The backend keeps switching even if this request gave up.
        } catch {
            guard !Task.isCancelled else { Toast.shared.dismiss(); return }
            postSwitchResult(L10n.t("切换失败：") + error.localizedDescription, ok: false)
            return
        }
        guard !Task.isCancelled else { Toast.shared.dismiss(); return }
        switchStage = L10n.t("卡已切换，模块正在重启并注册新号码（约 1–3 分钟）")
        let deadline = Date().addingTimeInterval(300)
        var onCard = false
        while Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { Toast.shared.dismiss(); return }
            guard let health = try? await calls.apiClient.esimHealth() else { continue }
            guard !Task.isCancelled else { Toast.shared.dismiss(); return }
            if Self.sameICCID(health.moduleICCID, iccid) {
                if !onCard {
                    onCard = true
                    switchStage = L10n.t("模块已读到新号码，正在注册网络")
                }
                if health.registered == true {
                    esimHealth = health
                    await reloadESIM(readerMode: false)
                    let seconds = Int(Date().timeIntervalSince(switchStarted ?? Date()))
                    let network = [OperatorName.display(health.operatorName), health.registration].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    await reloadNotes()
                    let number = (health.phoneNumber ?? "").isEmpty
                        ? L10n.t("卡里没写号码，可以点「填写号码」记下来。")
                        : L10n.t("本机号码 ") + (health.phoneNumber ?? "") + "。"
                    postSwitchResult(
                        L10n.t("已切换到 ") + profile.displayName + (network.isEmpty ? "" : "，" + network) + L10n.f("，用时 %@ 秒。", String(seconds)) + number + L10n.t("代理会自动恢复。"),
                        ok: true
                    )
                    return
                }
            }
        }
        guard !Task.isCancelled else { Toast.shared.dismiss(); return }
        await reloadESIM(readerMode: false)
        esimHealth = try? await calls.apiClient.esimHealth()
        let issue = esimHealth?.networkIssue.map { "：" + $0.title + "。" + $0.detail }
        postSwitchResult(
            onCard
                ? L10n.t("已切换到 ") + profile.displayName + (issue ?? L10n.t("，但 5 分钟内没注册上网络：可能没开通、已停机或当地没有信号。"))
                : L10n.t("5 分钟内没读到新号码。可以点「重启模块」再看看。"),
            ok: false
        )
    }

    @ViewBuilder
    private func diagnosticRows(_ diag: NetworkDiagnostic) -> some View {
        MoreInfoRow(
            label: L10n.t("USB 网卡"),
            value: diag.usbNetworkPresent ? L10n.t("已识别") : L10n.t("未识别")
        )
        if let route = diag.defaultRoute {
            Divider().padding(.leading, 12)
            MoreInfoRow(
                label: L10n.t("默认出口"),
                value: [route.interface, route.gateway].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: " -> ").isEmpty ? "--" : [route.interface, route.gateway].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " -> ")
            )
        }
        Divider().padding(.leading, 12)
        MoreInfoRow(label: "usbnet", value: diag.usbnetMode ?? "--")
        Divider().padding(.leading, 12)
        MoreInfoRow(
            label: L10n.t("蜂窝数据"),
            value: diag.activeContexts.map { $0.map(String.init).joined(separator: ", ") }
                .flatMap { $0.isEmpty ? nil : L10n.f("已激活 %@", $0) } ?? L10n.t("未激活")
        )
        Divider().padding(.leading, 12)
        MoreInfoRow(
            label: L10n.t("蜂窝 IP"),
            value: diag.pdpAddresses.map { $0.joined(separator: " · ") }
                .flatMap { $0.isEmpty ? nil : $0 } ?? L10n.t("无")
        )
        Divider().padding(.leading, 12)
        MoreInfoRow(
            label: "APN",
            value: diag.pdpContexts.map { $0.compactMap { ctx in
                [ctx.id.map(String.init), ctx.apn].compactMap { $0 }.joined(separator: ":")
            }.joined(separator: " · ") }.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.t("无")
        )
        if let usb = diag.usbDevice {
            Divider().padding(.leading, 12)
            MoreInfoRow(
                label: L10n.t("USB 枚举"),
                value: [usb.vendor, usb.product, usb.mode].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: " ").isEmpty ? "--" : [usb.vendor, usb.product, usb.mode].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "),
                detail: [usb.vendorID, usb.productID].compactMap { $0 }.joined(separator: ":")
            )
        }
        if let interfaces = diag.macInterfaces, !interfaces.isEmpty {
            Divider().padding(.leading, 12)
            ForEach(interfaces, id: \.name) { interface in
                HStack(spacing: 8) {
                    Text(interface.name ?? "--")
                        .font(.footnote.weight(.medium))
                    Text([interface.kind, interface.ipv4].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(interface.status == "active" ? "active" : "inactive")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(interface.status == "active" ? Color.green : Color.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
        if let errors = diag.errors, !errors.isEmpty {
            Divider().padding(.leading, 12)
            Text(L10n.t("读取部分诊断失败：") + errors.values.joined(separator: "；"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
    }

    private func loadNetworkDiagnostic() async {
        networkDiagBusy = true
        defer { networkDiagBusy = false }
        do {
            networkDiag = try await calls.apiClient.networkDiagnostic()
        } catch {
            postMessage(error.localizedDescription, failure: true)
        }
    }

    private func probePhonebook() async {
        probeBusy = true
        defer { probeBusy = false }
        do {
            probeResult = try await calls.apiClient.probeESIMPhonebook()
        } catch {
            postMessage(error.localizedDescription, failure: true)
        }
    }

    private var deleteConfirmBinding: Binding<Bool> {
        Binding(
            get: { deleteProfile != nil },
            set: { if !$0 { deleteProfile = nil } }
        )
    }

    private func eidDetail(_ eid: ESIMEID) -> String? {
        var parts: [String] = []
        if let aid = eid.aid, !aid.isEmpty { parts.append("AID \(aid)") }
        if let free = eid.freeNvram, !free.isEmpty { parts.append(L10n.f("可用 %@", free)) }
        if let firmware = eid.firmware, !firmware.isEmpty { parts.append(L10n.f("固件 %@", firmware)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func probeRow(_ label: String, _ ok: Bool?, _ okText: String, _ failText: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: (ok == true) ? "checkmark.circle.fill" : "xmark.circle")
                .font(.caption)
                .foregroundStyle(ok == true ? Color.green : Color.secondary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(ok == true ? okText : failText)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private static func maskIdentifier(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if value.count <= 8 { return value }
        return "\(value.prefix(4)) \(String(repeating: "•", count: max(4, value.count - 8))) \(value.suffix(4))"
    }
}

struct MoreSectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct MoreInfoRow: View {
    let label: String
    let value: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(value)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct MoreActionButton: View {
    let title: String
    var destructive = false
    let action: () async -> Void
    @State private var running = false

    var body: some View {
        Button {
            running = true
            Task {
                await action()
                running = false
            }
        } label: {
            HStack(spacing: 6) {
                if running { ProgressView().controlSize(.small) }
                Text(running ? L10n.t("处理中…") : title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .tint(destructive ? .red : nil)
        .disabled(running)
    }
}

/// 设置行开关：开关与标题同行、与标题对齐（iOS「设置」样式），
/// 说明文字在标题下方；保证多个开关行的开关位置一致。
private struct SettingToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 8)
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.regular)
                    .labelsHidden()
            }
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// 运营商显示名：把模块上报的英文名/代码规范化为中文（与网页端映射一致）。
private enum OperatorName {
    private static let map: [String: String] = [
        "CHN-UNICOM": "中国联通", "CHINA UNICOM": "中国联通", "UNICOM": "中国联通",
        "46001": "中国联通", "46006": "中国联通", "46009": "中国联通",
        "CHINA MOBILE": "中国移动", "CMCC": "中国移动", "CHN-CMCC": "中国移动",
        "46000": "中国移动", "46002": "中国移动", "46004": "中国移动",
        "46007": "中国移动", "46008": "中国移动",
        "CHINA TELECOM": "中国电信", "CHN-CT": "中国电信", "CTCC": "中国电信",
        "46003": "中国电信", "46005": "中国电信", "46011": "中国电信",
        "CBN": "中国广电", "CHN-CBN": "中国广电", "CHINA BROADNET": "中国广电", "46015": "中国广电",
    ]

    static func display(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let key = raw.trimmingCharacters(in: .whitespaces).uppercased()
        return map[key] ?? raw
    }
}


// MARK: - 设置页顶部状态卡（运营商 / SIM 接入 / 实时上下行速率）

/// 展示性状态卡片：运营商、SIM 接入状态、当前下载/上传速度。
/// 每 2 秒采样一次流量计数，用相邻两次采样计算实时速率（与网页端一致）。
struct DeviceStatusCard: View {
    @EnvironmentObject private var calls: CallCenter

    @State private var status: ModemStatus?
    @State private var traffic: NetworkTrafficSnapshot?
    @State private var rxRate: Double?
    @State private var txRate: Double?
    @State private var previous: NetworkTrafficSnapshot?

    private var simText: String {
        guard let inserted = status?.simInserted else { return "--" }
        return inserted ? L10n.t("已接入") : L10n.t("未接入")
    }

    private var operatorText: String {
        OperatorName.display(status?.operatorName) ?? "--"
    }

    private var signalText: String {
        guard let dbm = status?.signalDBM else { return "--" }
        return "\(dbm) dBm"
    }

    private var trafficText: String {
        guard let traffic, traffic.available else { return "--" }
        let bytes = Double(traffic.sessionTotal)
        if bytes >= 1_073_741_824 {
            return String(format: "%.1f GB", bytes / 1_073_741_824)
        }
        if bytes >= 1_048_576 {
            return String(format: "%.1f MB", bytes / 1_048_576)
        }
        return "\(Int(bytes / 1024)) KB"
    }

    var body: some View {
        VStack(spacing: 0) {
            MoreInfoRow(label: L10n.t("运营商"), value: operatorText)
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("SIM 卡接入"), value: simText)
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("网络模式"), value: status?.networkMode ?? "--")
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("信号强度"), value: signalText)
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("下载速度"), value: Self.rateText(rxRate))
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("上传速度"), value: Self.rateText(txRate))
            Divider().padding(.leading, 12)
            MoreInfoRow(label: L10n.t("本次流量"), value: trafficText)
            Divider().padding(.leading, 12)
            HStack(spacing: 8) {
                MoreActionButton(title: L10n.t("刷新")) {
                    await sampleOnce()
                }
                .frame(maxWidth: 100)
                Text(L10n.t("每 2 秒自动更新"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .modifier(PhoneCard())
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            while !Task.isCancelled {
                await sampleOnce()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func sampleOnce() async {
        if let modem = try? await calls.apiClient.modemStatus() {
            status = modem
        }
        guard let current = try? await calls.apiClient.networkTraffic(), current.available else {
            traffic = nil
            previous = nil
            rxRate = nil
            txRate = nil
            return
        }
        traffic = current
        if let previous, previous.interface == current.interface {
            let elapsed = Double(current.sampledAtMS - previous.sampledAtMS) / 1000.0
            if elapsed > 0 {
                rxRate = Double(current.rxBytes >= previous.rxBytes ? current.rxBytes - previous.rxBytes : 0) / elapsed
                txRate = Double(current.txBytes >= previous.txBytes ? current.txBytes - previous.txBytes : 0) / elapsed
            }
        }
        previous = current
    }

    private static func rateText(_ rate: Double?) -> String {
        guard let rate, rate >= 0 else { return "--" }
        if rate >= 1_048_576 {
            return String(format: "%.1f MB/s", rate / 1_048_576)
        }
        if rate >= 1024 {
            return String(format: "%.1f KB/s", rate / 1024)
        }
        return String(format: "%.0f B/s", rate)
    }
}


// MARK: - eSIM 弹窗（重命名 / 模块资料 / 下载 Profile）

struct ESIMProfileRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let profile: ESIMProfile
    let onSave: (String) -> Void
    @State private var name = ""
    @State private var saving = false

    var body: some View {
        VStack(spacing: 14) {
            Text(L10n.t("重命名 Profile"))
                .font(.title3.weight(.semibold))
            TextField(L10n.t("Profile 名称"), text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
            HStack(spacing: 10) {
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    saving = true
                    onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                } label: {
                    Text(L10n.t("保存"))
                        .frame(minWidth: 60)
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
        }
        .padding(20)
        .onAppear {
            name = profile.name ?? ""
        }
    }
}

struct ESIMProfileNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let profile: ESIMProfile
    let note: ESIMNote?
    var knownNumber: String? = nil
    let onSave: (String, String, String) -> Void
    @State private var label = ""
    @State private var phone = ""
    @State private var tags = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("模块资料"))
                .font(.title3.weight(.semibold))
            Text(L10n.t("资料保存在本机，按 ICCID 与当前 Profile 关联"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(L10n.t("模块内名称（可选）"), text: $label)
                .textFieldStyle(.roundedBorder)
            TextField(L10n.t("这张卡的号码，例如 +44 7700 900123"), text: $phone)
                .textFieldStyle(.roundedBorder)
            Text(L10n.t("很多 eSIM 卡里没写号码，读不出来。号码一般在运营商的开卡邮件、App 或账户页里，填一次就会一直显示。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(L10n.t("用途标签（可选）"), text: $tags)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                Spacer()
                Button(L10n.t("取消")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    onSave(
                        label.trimmingCharacters(in: .whitespacesAndNewlines),
                        phone.trimmingCharacters(in: .whitespacesAndNewlines),
                        tags.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    dismiss()
                } label: {
                    Text(L10n.t("保存"))
                        .frame(minWidth: 60)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(width: 320)
        .padding(20)
        .onAppear {
            label = note?.label ?? ""
            phone = (note?.phone ?? "").isEmpty ? (knownNumber ?? "") : (note?.phone ?? "")
            tags = note?.tags ?? ""
        }
    }
}

// MARK: - GPS 定位开关与详情（并入「通用」板块）

struct GPSPanel: View {
    @EnvironmentObject private var calls: CallCenter
    @State private var gps: GPSStatus?
    @State private var busy = false
    @State private var message = ""

    private var gpsText: String {
        guard let fix = gps?.lastFix,
              let lat = fix.latitude, let lng = fix.longitude else { return L10n.t("等待定位…") }
        return "\(lat), \(lng)"
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingToggleRow(
                title: L10n.t("GPS 定位"),
                subtitle: L10n.t("默认关闭；开启后仅在本机读取定位信息"),
                isOn: gpsBinding
            )
            if gps?.enabled == true {
                Divider().padding(.leading, 14)
                MoreInfoRow(label: L10n.t("坐标"), value: gpsText)
                Divider().padding(.leading, 12)
                HStack(spacing: 0) {
                    MoreInfoRow(label: L10n.t("卫星"), value: gps?.lastFix?.satellites ?? "--")
                        .frame(maxWidth: .infinity)
                    Divider().frame(height: 28)
                    MoreInfoRow(label: "HDOP", value: gps?.lastFix?.hdop ?? "--")
                        .frame(maxWidth: .infinity)
                }
                HStack(spacing: 8) {
                    MoreActionButton(title: L10n.t("立即刷新")) {
                        await refreshGPS()
                    }
                    .frame(maxWidth: 120)
                    if !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            while !Task.isCancelled {
                if let current = try? await calls.apiClient.gpsStatus() {
                    gps = current
                }
                let intervalNs: UInt64 = (gps?.enabled == true) ? 5_000_000_000 : 30_000_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    private var gpsBinding: Binding<Bool> {
        Binding(
            get: { gps?.enabled == true },
            set: { enable in
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        if enable {
                            let resp = try await calls.apiClient.gpsStart()
                            gps = GPSStatus(enabled: resp.enabled, lastFix: resp.lastFix)
                            message = L10n.t("已启动定位")
                        } else {
                            _ = try await calls.apiClient.gpsStop()
                            gps = GPSStatus(enabled: false, lastFix: nil)
                            message = L10n.t("已停止定位")
                        }
                        NotificationCenter.default.post(name: Notification.Name("DJOneHubGPSChanged"), object: nil)
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
        )
    }

    private func refreshGPS() async {
        busy = true
        defer { busy = false }
        do {
            let fix = try await calls.apiClient.gpsRefresh()
            gps = GPSStatus(enabled: true, lastFix: fix)
            message = L10n.t("定位已刷新")
        } catch {
            message = error.localizedDescription
        }
    }
}
