import SwiftUI
import AppKit

// MARK: - 标签页

private enum PhoneTab: String, CaseIterable, Identifiable {
    case proxy = "蜂窝代理"
    case dial = "拨号"
    case recents = "最近通话"
    case messages = "短信"
    case contacts = "通讯录"
    case module = "模块与网络"
    case updates = "软件更新"
    case settings = "设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .proxy: return "antenna.radiowaves.left.and.right"
        case .dial: return "circle.grid.3x3.fill"
        case .recents: return "clock.fill"
        case .messages: return "message.fill"
        case .contacts: return "person.crop.circle.fill"
        case .module: return "externaldrive.connected.to.line.below"
        case .updates: return "arrow.down.app"
        case .settings: return "gearshape.fill"
        }
    }
}

enum PhoneStyle {
    static let green = Color.green
    /// 界面打底：浅色纯白、深色近黑，去掉灰色底。
    static let appBackgroundNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.09, alpha: 1)
            : NSColor.white
    }
    static let appBackground = Color(nsColor: appBackgroundNS)
}

// MARK: - 主视图

struct PhoneAppView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var systemNotifications: SystemNotifications
    @EnvironmentObject private var proxy: ProxyCenter
    @State private var tab: PhoneTab = .proxy
    @State private var pendingSMSRecipient: String?

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("DJOneHub").font(.system(size: 22, weight: .bold, design: .rounded))
                        Text("蜂窝连接工作台").font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 28).padding(.horizontal, 16)
                    if proxy.fleetMode && !proxy.modules.isEmpty {
                        ModuleSwitcher().padding(.horizontal, 10).padding(.top, -10)
                    }
                    VStack(spacing: 6) {
                        ForEach(PhoneTab.allCases) { item in
                            Button { tab = item } label: {
                                Label(item.rawValue, systemImage: item.icon)
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                    .foregroundStyle(tab == item ? Color.white : Color.primary)
                                    .background(tab == item ? Color(red: 0.05, green: 0.48, blue: 0.39) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).modifier(SidebarFocusAppearance())
                        }
                    }.padding(.horizontal, 10)
                    Spacer()
                    Label("关闭窗口后继续运行", systemImage: "menubar.rectangle")
                        .font(.caption2).foregroundStyle(.secondary).padding(14)
                }.frame(width: 185).background(Color(nsColor: .windowBackgroundColor))
                Divider()
                Group {
                    switch tab {
                    case .proxy:
                        ProxyDashboard()
                    case .dial:
                        DialPadView()
                    case .recents:
                        RecentsView()
                    case .messages:
                        MessagesView(pendingRecipient: $pendingSMSRecipient)
                    case .contacts:
                        ContactsView(onComposeSMS: { phone in
                            pendingSMSRecipient = phone
                            tab = .messages
                        })
                    case .module:
                        ScrollView { MoreView().padding(24) }
                    case .updates:
                        SoftwareUpdateView()
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Pages load for the selected module; switching modules reloads them.
                .id(proxy.scopeKey)
                .overlay { ToastOverlay() }
            }
            .id(settings.language.rawValue)
            if let call = calls.activeCall {
                CallActiveView(call: call)
                    // macOS 26 透明窗口下 move 过渡会偶发触发内容颠倒渲染，
                    // 改用纯淡入避免翻转，保持接通动画平滑。
                    .transition(.opacity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("DJOneHubShowUpdates"))) { _ in tab = .updates }
        .onReceive(systemNotifications.$destination) { destination in
            switch destination {
            case "messages": tab = .messages
            case "recents", "phone": tab = .recents
            case "settings": tab = .settings
            default: break
            }
        }
        .animation(.easeInOut(duration: 0.22), value: calls.activeCall?.id)
        .frame(minWidth: 880, minHeight: 660)
        // 主体：系统连续圆角，与玻璃窗口形状一致（macOS 26 窗口主体圆角 20pt）
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(PhoneStyle.appBackground)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tint(PhoneStyle.green)
        .preferredColorScheme(settings.appearance.colorScheme)
    }
}

struct SidebarFocusAppearance: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            // The selected row already has its own highlight; suppress the square system halo.
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

struct PhoneCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.thinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 2)
            )
    }
}

// MARK: - 拨号键盘

struct DialPadView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var contacts: ContactStore
    @EnvironmentObject private var aiSettings: AICallSettings
    @AppStorage("dialCountry") private var dialCountry = "CN"
    @AppStorage("dialWithTranslate") private var dialWithTranslate = false
    @AppStorage("dialTranslateLanguage") private var dialTranslateLangID = "English"
    @State private var pickingCountry = false
    @State private var aiDialing = false
    @State private var userPickedLangForInput = false

    /// The number the module will dial, with the chosen country's code.
    private var dialTarget: String { DialCountry.international(calls.numberInput, country: dialCountry) }

    private func dialNow() {
        if dialWithTranslate && aiSettings.isConfigured {
            calls.dialWithTranslate(dialTarget, language: CallLanguage.find(dialTranslateLangID))
        } else {
            calls.dial(dialTarget)
        }
    }

    /// 完整/后缀匹配到的联系人（显示头像与姓名）
    private var matchedContact: ContactStore.Contact? {
        let query = calls.numberInput.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        return contacts.contact(for: query)
    }

    /// 前缀匹配的联系人建议（最多 3 个，点选自动填入号码）
    private var dialSuggestions: [ContactStore.Contact] {
        let query = calls.numberInput.trimmingCharacters(in: .whitespaces)
        guard matchedContact == nil, query.count >= 2 else { return [] }
        let target = ContactStore.normalized(query)
        guard !target.isEmpty else { return [] }
        return Array(
            contacts.contacts.filter { contact in
                contact.phones.contains { $0.hasPrefix(target) }
            }.prefix(3)
        )
    }

    private struct DialKeySpec: Hashable {
        let digit: String
        let letters: String
    }

    private static let rows: [[DialKeySpec]] = [
        [DialKeySpec(digit: "1", letters: ""), DialKeySpec(digit: "2", letters: "ABC"), DialKeySpec(digit: "3", letters: "DEF")],
        [DialKeySpec(digit: "4", letters: "GHI"), DialKeySpec(digit: "5", letters: "JKL"), DialKeySpec(digit: "6", letters: "MNO")],
        [DialKeySpec(digit: "7", letters: "PQRS"), DialKeySpec(digit: "8", letters: "TUV"), DialKeySpec(digit: "9", letters: "WXYZ")],
        [DialKeySpec(digit: "*", letters: ""), DialKeySpec(digit: "0", letters: "+"), DialKeySpec(digit: "#", letters: "")]
    ]

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 6)

            Button {
                pickingCountry = true
            } label: {
                HStack(spacing: 6) {
                    if let country = DialCountry.find(dialCountry) {
                        Text(country.flag)
                        Text(country.name + " +" + country.code)
                    } else {
                        Text(L10n.t("不加国家码"))
                    }
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $pickingCountry) {
                DialCountryPicker(selection: $dialCountry)
            }

            Text(calls.numberInput.isEmpty ? L10n.t("输入号码") : calls.numberInput)
                .font(.system(size: 34, weight: .light, design: .rounded))
                .foregroundStyle(calls.numberInput.isEmpty ? Color.secondary : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(height: 46)
                .padding(.horizontal, 24)
                .contentTransition(.numericText())

            // 联系人识别：号码下方小字蓝色显示，固定高度避免挤占拨号键布局
            Group {
                if let matched = matchedContact {
                    Text(matched.name)
                        .contentTransition(.opacity)
                } else if !dialSuggestions.isEmpty {
                    Button {
                        let first = dialSuggestions[0]
                        calls.numberInput = first.phones.first ?? first.name
                    } label: {
                        Text(dialSuggestions.map(\.name).joined(separator: "、"))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.blue)
            .lineLimit(1)
            .frame(height: 20)
            .padding(.horizontal, 24)

            Text(!dialTarget.isEmpty && dialTarget != calls.numberInput.trimmingCharacters(in: .whitespaces) ? L10n.t("将拨打 ") + dialTarget : " ")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(height: 16)
                .padding(.top, -10)

            // One-click "dial with simultaneous interpretation" bar
            HStack(spacing: 8) {
                Button {
                    dialWithTranslate.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: dialWithTranslate ? "checkmark.circle.fill" : "waveform.and.mic")
                            .foregroundStyle(dialWithTranslate ? PhoneStyle.green : .secondary)
                        Text(dialWithTranslate ? "接通自动开同传" : "带 AI 同传拨打")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(dialWithTranslate ? PhoneStyle.green.opacity(0.14) : Color.secondary.opacity(0.1))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!aiSettings.isConfigured)
                .help(aiSettings.isConfigured ? "开启后拨号即预热，对方一接听立刻进入同声传译" : "先到 设置 › AI 通话助手 填 API Key")

                if dialWithTranslate && aiSettings.isConfigured {
                    Picker("", selection: Binding(
                        get: { dialTranslateLangID },
                        set: {
                            dialTranslateLangID = $0
                            userPickedLangForInput = true
                        }
                    )) {
                        ForEach(CallLanguage.all) { Text("客户说\($0.name)").tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 136)

                    HStack(spacing: 4) {
                        Circle().fill(PhoneStyle.green).frame(width: 6, height: 6)
                        Text(aiSettings.activeModelShortName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .help("当前将启动的 AI 同传模型：\(aiSettings.activeModelBadgeText)")
                }
            }
            .onChange(of: dialTarget) { newTarget in
                guard !userPickedLangForInput, !newTarget.isEmpty else { return }
                dialTranslateLangID = CallLanguage.preferred(for: newTarget).id
            }
            .onChange(of: calls.numberInput) { newValue in
                if newValue.isEmpty { userPickedLangForInput = false }
            }

            VStack(spacing: 12) {
                ForEach(Self.rows, id: \.self) { row in
                    HStack(spacing: 22) {
                        ForEach(row, id: \.digit) { key in
                            DialKey(digit: key.digit, letters: key.letters) {
                                calls.numberInput.append(key.digit)
                            }
                        }
                    }
                }
                HStack(spacing: 22) {
                    Button {
                        aiDialing = true
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 22, weight: .semibold))
                            Text(L10n.t("AI 代打")).font(.caption2)
                        }
                        .foregroundStyle(.purple)
                        .frame(width: 76, height: 76)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("告诉 AI 要办什么事，让它用对方的语言替你打"))
                    .disabled(calls.numberInput.trimmingCharacters(in: .whitespaces).isEmpty || calls.isDialing)
                    .opacity(calls.numberInput.trimmingCharacters(in: .whitespaces).isEmpty ? 0.4 : 1)
                    Button {
                        dialNow()
                    } label: {
                        ZStack {
                            Circle().fill(Color.green).frame(width: 76, height: 76)
                            Image(systemName: "phone.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(calls.numberInput.trimmingCharacters(in: .whitespaces).isEmpty || calls.isDialing)
                    .opacity(calls.numberInput.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)

                    Button {
                        if !calls.numberInput.isEmpty {
                            calls.numberInput.removeLast()
                        }
                    } label: {
                        Image(systemName: "delete.left")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(.secondary)
                            .frame(width: 76, height: 76)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)

            if let error = calls.lastActionError ?? (!calls.isOnline ? calls.lastError : nil) {
                Text(calls.lastActionError == nil ? L10n.f("无法连接 DJOneHub 后台：%@", error) : error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 6)
        }
        .padding(.bottom, 16)
        .modifier(DialKeyboardMonitor(
            isEnabled: { calls.activeCall == nil && !pickingCountry && !aiDialing },
            onKey: handleDialKey
        ))
        .sheet(isPresented: $aiDialing) { AIDialSheet(number: dialTarget) }
    }

    private func handleDialKey(_ key: String) -> Bool {
        switch key {
        case "0"..."9", "*", "#", "+":
            calls.numberInput.append(key)
            return true
        case "\u{7F}", "\u{08}":
            if !calls.numberInput.isEmpty {
                calls.numberInput.removeLast()
            }
            return true
        case "\r", "\n":
            guard !calls.numberInput.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            dialNow()
            return true
        default:
            return false
        }
    }
}

/// 拨号页专用：系统键盘直接输入数字（仅在拨号页可见、无通话、无弹窗时生效，且不吞掉未处理按键）
private struct DialKeyboardMonitor: ViewModifier {
    let isEnabled: () -> Bool
    let onKey: (String) -> Bool

    @MainActor
    private final class Coordinator: ObservableObject {
        var isEnabled: () -> Bool = { false }
        var onKey: (String) -> Bool = { _ in false }
        var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled() else { return event }
                guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                    return event
                }
                guard let window = event.window,
                      window == NSApp.keyWindow,
                      window.attachedSheet == nil,
                      window.sheets.isEmpty
                else { return event }
                if let responder = window.firstResponder, responder is NSTextView {
                    return event
                }
                guard let chars = event.characters, !chars.isEmpty else { return event }
                var handledAny = false
                for ch in chars {
                    if self.onKey(String(ch)) {
                        handledAny = true
                    } else {
                        return event
                    }
                }
                return handledAny ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    @StateObject private var coordinator = Coordinator()

    func body(content: Content) -> some View {
        coordinator.isEnabled = isEnabled
        coordinator.onKey = onKey
        return content
            .onAppear { coordinator.install() }
            .onDisappear { coordinator.uninstall() }
    }
}

private struct DialKey: View {
    let digit: String
    let letters: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)
                    .frame(width: 66, height: 66)
                VStack(spacing: 0) {
                    Text(digit)
                        .font(.system(size: 27, weight: .regular, design: .rounded))
                        .foregroundStyle(.primary)
                    if !letters.isEmpty {
                        Text(letters)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 74, height: 74)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside && !hovering {
                hovering = true
                NSCursor.pointingHand.push()
            } else if !inside && hovering {
                hovering = false
                NSCursor.pop()
            }
        }
        .onDisappear {
            if hovering {
                hovering = false
                NSCursor.pop()
            }
        }
    }
}

// MARK: - 缓存日期格式化器（避免每次 SwiftUI 渲染重复创建 DateFormatter）

@MainActor
private enum PhoneDateFormat {
    static let recentsTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    static let recentsFullEN: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "M/d HH:mm"
        return f
    }()
    static let recentsFullZH: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()
    static let recordingMeta: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
    static let smsWeekdayEN: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEEE"
        return f
    }()
    static let smsWeekdayZH: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEEE"
        return f
    }()
    static let smsShortDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yy/M/d"
        return f
    }()
    static let smsThreadEN: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMM d, EEE HH:mm"
        return f
    }()
    static let smsThreadZH: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE HH:mm"
        return f
    }()
}

// MARK: - 最近通话

@MainActor
private final class RecordingPlayer: NSObject, ObservableObject, NSSoundDelegate {
    @Published var playingID: String?
    private var sound: NSSound?

    func toggle(_ file: RecordingFile) {
        if playingID == file.id {
            stop()
            return
        }
        stop()
        guard let newSound = NSSound(contentsOf: file.url, byReference: true) else { return }
        newSound.delegate = self
        if newSound.play() {
            sound = newSound
            playingID = file.id
        }
    }

    func stop() {
        sound?.delegate = nil
        sound?.stop()
        sound = nil
        playingID = nil
    }

    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.sound === sound else { return }
            self.sound = nil
            self.playingID = nil
        }
    }
}

struct RecentsView: View {
    private enum Section: String, CaseIterable, Identifiable {
        case calls = "全部通话"
        case aiNotes = "AI 谈话纪要"
        var id: String { rawValue }
    }

    @EnvironmentObject private var calls: CallCenter
    @State private var section: Section = .calls
    @State private var recordings: [RecordingFile] = []
    @State private var aiRecords: [AICallRecord] = []
    @State private var selectedAIRecordID: String?
    @State private var expanded: Set<String> = []
    @StateObject private var player = RecordingPlayer()
    @State private var recordingsTask: Task<Void, Never>?

    private func recordings(for call: CallRecord) -> [RecordingFile] {
        let start = call.startedAt.addingTimeInterval(-90).timeIntervalSince1970
        let end = (call.endedAt ?? call.startedAt.addingTimeInterval(600))
            .addingTimeInterval(90).timeIntervalSince1970
        return recordings
            .filter { $0.date.timeIntervalSince1970 >= start && $0.date.timeIntervalSince1970 <= end }
            .sorted { $0.date < $1.date }
    }

    private func aiRecord(for call: CallRecord) -> AICallRecord? {
        if let exact = aiRecords.first(where: { $0.id == call.id }) { return exact }
        let start = call.startedAt.addingTimeInterval(-90).timeIntervalSince1970
        let end = (call.endedAt ?? call.startedAt.addingTimeInterval(600))
            .addingTimeInterval(90).timeIntervalSince1970
        return aiRecords.first { r in
            let t = r.date.timeIntervalSince1970
            return t >= start && t <= end
        }
    }

    private func refreshAIRecords() {
        aiRecords = AICallHistory.load()
    }

    private func refreshRecordings() {
        guard !DJOneHubAPI.reviewSafe else {
            recordings = []
            return
        }
        recordingsTask?.cancel()
        recordingsTask = Task {
            let loaded = await Task.detached(priority: .utility) { () -> [RecordingFile] in
                let fm = FileManager.default
                guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                    return []
                }
                let dir = base.appendingPathComponent("DJOneHub/recordings", isDirectory: true)
                let files = (try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                return files
                    .filter { $0.pathExtension.lowercased() == "wav" }
                    .compactMap { url -> RecordingFile? in
                        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                        return RecordingFile(
                            id: url.lastPathComponent,
                            url: url,
                            size: Int64(values?.fileSize ?? 0),
                            date: values?.creationDate ?? .distantPast
                        )
                    }
                    .sorted { $0.date > $1.date }
            }.value
            guard !Task.isCancelled else { return }
            recordings = loaded
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top segmented switcher: All Calls vs AI Business Call Logs & Summaries
            HStack(spacing: 12) {
                Picker("", selection: $section) {
                    Text(L10n.t("全部通话")).tag(Section.calls)
                    Text(aiRecords.isEmpty ? "AI 谈话纪要" : "AI 谈话纪要 (\(aiRecords.count))")
                        .tag(Section.aiNotes)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            if section == .aiNotes {
                AICallHistoryView(initialSelectedID: selectedAIRecordID)
                    .id(selectedAIRecordID ?? "all")
            } else if calls.history.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "phone.arrow.up.right")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("暂无通话记录"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(calls.history) { call in
                            let matchedAI = aiRecord(for: call)
                            VStack(spacing: 8) {
                                RecentsRow(
                                    call: call,
                                    expanded: expanded.contains(call.id),
                                    recordingCount: recordings(for: call).count,
                                    hasAISummary: matchedAI != nil,
                                    onToggle: {
                                        if expanded.contains(call.id) {
                                            expanded.remove(call.id)
                                        } else {
                                            expanded.insert(call.id)
                                        }
                                    },
                                    onDial: {
                                        if let number = call.number, !number.isEmpty {
                                            calls.dialNumber(number)
                                        }
                                    }
                                )
                                .modifier(PhoneCard())
                                if expanded.contains(call.id) {
                                    if let matchedAI {
                                        VStack(alignment: .leading, spacing: 8) {
                                            StructuredSummaryCard(
                                                summary: matchedAI.structuredSummary,
                                                fallbackText: matchedAI.summary,
                                                title: "AI 谈话概要",
                                                compact: true
                                            )
                                            HStack {
                                                Spacer()
                                                Button {
                                                    selectedAIRecordID = matchedAI.id
                                                    section = .aiNotes
                                                } label: {
                                                    Label("查看完整双语聊天记录", systemImage: "text.bubble")
                                                        .font(.caption)
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                            }
                                        }
                                        .modifier(PhoneCard())
                                        .transition(.opacity)
                                    }
                                    RecentsRecordingsSection(
                                        recordings: recordings(for: call),
                                        playingID: player.playingID,
                                        onPlay: { player.toggle($0) }
                                    )
                                    .modifier(PhoneCard())
                                    .transition(.opacity)
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            refreshRecordings()
            refreshAIRecords()
        }
        .onDisappear {
            player.stop()
            recordingsTask?.cancel()
            recordingsTask = nil
        }
        .onChange(of: calls.history) { _ in
            refreshRecordings()
            refreshAIRecords()
        }
        .onReceive(NotificationCenter.default.publisher(for: AICallHistory.changed)) { _ in
            refreshAIRecords()
        }
    }
}

private struct RecentsRow: View {
    @EnvironmentObject private var contacts: ContactStore
    let call: CallRecord
    var expanded = false
    var recordingCount = 0
    var hasAISummary = false
    let onToggle: () -> Void
    let onDial: () -> Void

    private var icon: (name: String, color: Color, label: String) {
        if call.missed {
            return ("phone.down.fill", .red, L10n.t("未接来电"))
        }
        switch call.direction {
        case "outgoing":
            return ("phone.arrow.up.right.fill", .green, L10n.t("已拨出"))
        default:
            return ("phone.arrow.down.left.fill", Color.blue, L10n.t("已接听"))
        }
    }

    private var timeText: String {
        if let endedAt = call.endedAt {
            let seconds = max(0, Int(endedAt.timeIntervalSince(call.startedAt)))
            if seconds >= 60 {
                return String(format: "%d:%02d", seconds / 60, seconds % 60)
            }
            return L10n.f("%@ 秒", String(seconds))
        }
        return ""
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    Image(systemName: icon.name)
                        .font(.system(size: 14))
                        .foregroundStyle(icon.color)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(contacts.displayName(for: call.number))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(RecentsRow.dateText(call.startedAt))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 2) {
                        if call.missed {
                            Text(L10n.t("未接"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                        } else {
                            Text(timeText)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        if hasAISummary {
                            Label("AI 纪要", systemImage: "doc.text.magnifyingglass")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        if recordingCount > 0 {
                            Label(L10n.f("%@ 段录音", String(recordingCount)), systemImage: "waveform")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDial) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(PhoneStyle.green))
            }
            .buttonStyle(.plain)
            .disabled(call.number?.isEmpty ?? true)
            .opacity(call.number?.isEmpty ?? true ? 0.4 : 1)
            .help(L10n.t("拨号"))
        }
        .padding(.vertical, 5)
    }

    private static func dateText(_ date: Date) -> String {
        let isEN = L10n.effectiveLanguage == .en
        let time = PhoneDateFormat.recentsTime.string(from: date)
        if Calendar.current.isDateInToday(date) {
            return isEN ? time : "今天 " + time
        } else if Calendar.current.isDateInYesterday(date) {
            return (isEN ? "Yesterday " : "昨天 ") + time
        } else {
            return (isEN ? PhoneDateFormat.recentsFullEN : PhoneDateFormat.recentsFullZH).string(from: date)
        }
    }
}

// MARK: - 通话记录下的录音

private struct RecentsRecordingsSection: View {
    let recordings: [RecordingFile]
    let playingID: String?
    let onPlay: (RecordingFile) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if recordings.isEmpty {
                Text(L10n.t("该通话没有录音"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(Array(recordings.enumerated()), id: \.element.id) { index, file in
                    HStack(spacing: 10) {
                        Button {
                            onPlay(file)
                        } label: {
                            Image(systemName: playingID == file.id ? "stop.fill" : "play.fill")
                                .font(.caption.weight(.semibold))
                                .frame(width: 22)
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.t("通话录音"))
                                .font(.footnote.weight(.medium))
                            Text(recordingMeta(file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        } label: {
                            Image(systemName: "folder")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("在 Finder 中显示"))
                    }
                    .padding(.vertical, 4)
                    if index < recordings.count - 1 {
                        Divider().padding(.leading, 40)
                    }
                }
            }
        }
    }

    private func recordingMeta(_ file: RecordingFile) -> String {
        let size: String
        if file.size < 1_048_576 {
            size = "\(file.size / 1024) KB"
        } else {
            size = String(format: "%.1f MB", Double(file.size) / 1_048_576)
        }
        return "\(PhoneDateFormat.recordingMeta.string(from: file.date)) · \(size)"
    }
}

// MARK: - 短信会话

private struct SentSMS: Identifiable, Equatable {
    let phone: String
    let content: String
    let sentAt: Date
    var id: String { "\(phone)\u{0}\(sentAt.timeIntervalSince1970)\u{0}\(content)" }
}

private func smsThreadKey(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "未知号码" }
    if trimmed.allSatisfy({ $0.isNumber || "+- ()".contains($0) }) {
        let normalized = ContactStore.normalized(trimmed)
        if !normalized.isEmpty { return normalized }
    }
    return trimmed
}

private struct Conversation: Identifiable {
    let key: String
    let sender: String
    let lastContent: String
    let lastTime: Date
    /// Multi-module mode: the module that last received from this sender.
    var module: String? = nil
    /// The code in the newest message when that message was received.
    var code: String? = nil
    var unread = false
    var id: String { key }
}

/// Last time each conversation was opened, so new messages show a dot like
/// on a phone.
private enum SMSReadMarks {
    private static let key = "djonehub.smsLastRead"
    static func get() -> [String: Double]? { UserDefaults.standard.dictionary(forKey: key) as? [String: Double] }
    static func mark(_ sender: String, at date: Date = Date()) {
        var marks = get() ?? [:]
        marks[sender] = date.timeIntervalSince1970
        UserDefaults.standard.set(marks, forKey: key)
    }
    static func markAll(_ senders: [String]) {
        var marks = get() ?? [:]
        let now = Date().timeIntervalSince1970
        for sender in senders where marks[sender] == nil { marks[sender] = now }
        UserDefaults.standard.set(marks, forKey: key)
    }
}

/// The message text with its verification code picked out in color, so a
/// long message shows the code at a glance. The code may be written with a
/// letter prefix or split ("G-469200", "623-819").
func smsCodeHighlighted(_ text: String, code: String?, color: Color = .orange) -> AttributedString {
    var result = AttributedString(text)
    guard let code, !code.isEmpty else { return result }
    let pattern = code.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[-\\s]?")
    guard let regex = try? NSRegularExpression(pattern: "(?<![0-9])" + pattern + "(?![0-9])"),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          let range = Range(match.range, in: text),
          let lower = AttributedString.Index(range.lowerBound, within: result),
          let upper = AttributedString.Index(range.upperBound, within: result)
    else { return result }
    result[lower..<upper].foregroundColor = color
    result[lower..<upper].font = .body.weight(.bold)
    return result
}

/// Puts a code on the clipboard and says so.
@MainActor
func copySMSCode(_ code: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code, forType: .string)
    Toast.shared.show(L10n.f("验证码 %@ 已复制", code), .success)
}

private enum ThreadItem: Identifiable {
    case received(SMSMessage)
    case sent(SentSMS)

    var id: String {
        switch self {
        case let .received(message): return message.identity
        case let .sent(message): return message.id
        }
    }

    var date: Date {
        switch self {
        case let .received(message): return message.timestamp
        case let .sent(message): return message.sentAt
        }
    }

    var content: String {
        switch self {
        case let .received(message): return message.content
        case let .sent(message): return message.content
        }
    }

    var isSent: Bool {
        if case .sent = self { return true }
        return false
    }
}

private struct MessagesView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var contacts: ContactStore
    @Binding var pendingRecipient: String?
    @State private var received: [SMSMessage] = []
    @State private var sent: [SentSMS] = []
    @State private var selected: String?
    @State private var loading = false
    @State private var error: String?
    @State private var showingComposer = false
    @State private var showingClearSMSConfirmation = false
    @State private var composerRecipient = ""
    @State private var ownNumber = ""
    @State private var autoCleanupME = true
    @State private var cardCapability: CardCapability?
    @State private var showingQRSMS = false
    @State private var readMarks: [String: Double] = SMSReadMarks.get() ?? [:]
    @State private var search = ""
    @State private var telegramOn = false

    private var conversations: [Conversation] {
        var latest: [String: (sender: String, content: String, date: Date)] = [:]
        for message in received {
            let sender = message.sender.isEmpty ? "未知号码" : message.sender
            let key = smsThreadKey(sender)
            if let current = latest[key] {
                if message.timestamp > current.date {
                    latest[key] = (sender, message.content, message.timestamp)
                }
            } else {
                latest[key] = (sender, message.content, message.timestamp)
            }
        }
        for message in sent {
            let sender = message.phone.isEmpty ? "未知号码" : message.phone
            let key = smsThreadKey(sender)
            if let current = latest[key] {
                if message.sentAt > current.date {
                    latest[key] = (current.sender, message.content, message.sentAt)
                }
            } else {
                latest[key] = (sender, message.content, message.sentAt)
            }
        }
        let marks = readMarks
        return latest
            .map { entry -> Conversation in
                let newest = latestReceived(forKey: entry.key)
                let isReceivedLast = newest.map { $0.timestamp >= entry.value.date } ?? false
                var conversation = Conversation(
                    key: entry.key,
                    sender: entry.value.sender,
                    lastContent: entry.value.content,
                    lastTime: entry.value.date,
                    module: newest?.moduleName
                )
                if isReceivedLast, let code = newest?.code, !code.isEmpty { conversation.code = code }
                if isReceivedLast, let newest {
                    let readAt = max(marks[entry.key] ?? 0, marks[entry.value.sender] ?? 0)
                    conversation.unread = newest.timestamp.timeIntervalSince1970 > readAt
                }
                return conversation
            }
            .sorted { $0.lastTime > $1.lastTime }
    }

    /// Conversations matching the search box: name, number, any message text or code.
    private var shownConversations: [Conversation] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return conversations }
        let hits = Set(
            received.filter { $0.content.lowercased().contains(query) || ($0.code ?? "").contains(query) }
                .map { smsThreadKey($0.sender) }
            + sent.filter { $0.content.lowercased().contains(query) }.map { smsThreadKey($0.phone) }
        )
        return conversations.filter {
            hits.contains($0.key)
                || $0.sender.lowercased().contains(query)
                || contacts.displayName(for: $0.sender).lowercased().contains(query)
        }
    }

    private func latestReceived(forKey key: String) -> SMSMessage? {
        received
            .filter { smsThreadKey($0.sender) == key }
            .max { $0.timestamp < $1.timestamp }
    }

    private func threadItems(for sender: String) -> [ThreadItem] {
        let key = smsThreadKey(sender)
        var items: [ThreadItem] = []
        items += received
            .filter { smsThreadKey($0.sender) == key }
            .map { .received($0) }
        items += sent
            .filter { smsThreadKey($0.phone) == key }
            .map { .sent($0) }
        return items.sorted { $0.date < $1.date }
    }

    private var autoCleanupBinding: Binding<Bool> {
        Binding(
            get: { autoCleanupME },
            set: { enabled in
                let previous = autoCleanupME
                autoCleanupME = enabled
                Task {
                    do {
                        try await calls.apiClient.setSMSAutoCleanup(enabled)
                    } catch {
                        autoCleanupME = previous
                        self.error = error.localizedDescription
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.t("短信"))
                    .font(.title3.weight(.semibold))
                if !ownNumber.isEmpty {
                    Text(ownNumber)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                Button {
                    composerRecipient = ""
                    showingComposer = true
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .help(L10n.t("撰写新短信"))
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .disabled(loading)
                .help(L10n.t("刷新"))
                Menu {
                    Toggle(L10n.t("读取后自动清理模块短信"), isOn: autoCleanupBinding)
                    Divider()
                    Button(L10n.t("清空全部短信…"), role: .destructive) {
                        showingClearSMSConfirmation = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body.weight(.semibold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.t("更多"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if let capability = cardCapability, capability.dataOnly {
                CardCapabilityBanner(capability: capability)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
            }

            HStack(spacing: 0) {
                conversationList
                    .frame(width: 300)
                Divider()
                Group {
                    if let sender = selected {
                        ThreadView(
                            sender: sender,
                            module: latestReceived(forKey: smsThreadKey(sender))?.moduleName,
                            telegramOn: telegramOn,
                            items: threadItems(for: sender),
                            onSend: send
                        )
                        .id(smsThreadKey(sender))
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 30))
                                .foregroundStyle(.tertiary)
                            Text(L10n.t("在左边选一条短信查看"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            if let identity = try? await calls.apiClient.simIdentity() { ownNumber = identity.phoneNumber }
            if let status = try? await calls.apiClient.smsStatus() { autoCleanupME = status.autoCleanupME }
            if let forward = try? await calls.apiClient.smsForwardSettings() { telegramOn = forward.telegramConfigured }
            var round = 0
            while !Task.isCancelled {
                if round % 6 == 0, let modem = try? await calls.apiClient.modemStatus() {
                    cardCapability = modem.cardCapability
                }
                round += 1
                await load()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .overlay {
            if showingComposer {
                ZStack {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture {
                            showingComposer = false
                            pendingRecipient = nil
                        }
                    ComposeMessageView(
                        initialRecipient: composerRecipient,
                        onSend: { phone, content in
                            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                            sent.append(SentSMS(phone: phone, content: trimmed, sentAt: Date()))
                            open(phone)
                            showingComposer = false
                            pendingRecipient = nil
                        },
                        onClose: {
                            showingComposer = false
                            pendingRecipient = nil
                        }
                    )
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .animation(.easeInOut(duration: 0.18), value: showingComposer)
            }
        }
        .task(id: pendingRecipient) {
            if let pendingRecipient, !pendingRecipient.isEmpty {
                composerRecipient = pendingRecipient
                showingComposer = true
            }
        }
        .alert(L10n.t("清空全部短信？"), isPresented: $showingClearSMSConfirmation) {
            Button(L10n.t("删除"), role: .destructive) {
                Task { await clearModuleSMS() }
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(L10n.t("这会删除 SIM 卡和模块存储中的全部短信，无法恢复。"))
        }
    }

    private var conversationList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("搜索短信或验证码"), text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Button {
                    showingQRSMS = true
                } label: {
                    Text(L10n.t("扫码")).font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.secondary.opacity(0.3)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("扫码发短信（如谷歌登录验证）"))
                .sheet(isPresented: $showingQRSMS, onDismiss: { Task { await load() } }) {
                    QRSMSSheet(ownNumber: ownNumber, capability: cardCapability)
                        .environmentObject(calls)
                }
            }
            .padding(10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shownConversations) { conversation in
                        Button {
                            open(conversation.sender)
                        } label: {
                            ConversationRow(
                                conversation: conversation,
                                selected: selected.map(smsThreadKey) == conversation.key
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .overlay {
                if shownConversations.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: search.isEmpty ? "message.fill" : "magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                        Text(search.isEmpty ? L10n.t("暂无短信") : L10n.t("没有找到"))
                            .font(.body)
                            .foregroundStyle(.secondary)
                        if search.isEmpty, cardCapability?.dataOnly == true {
                            Text(L10n.t("当前号码是流量卡，不会收到短信"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding()
                }
            }
        }
    }

    private func open(_ sender: String) {
        selected = sender
        SMSReadMarks.mark(smsThreadKey(sender))
        readMarks = SMSReadMarks.get() ?? [:]
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let nextReceived = try await calls.apiClient.messages()
            if received != nextReceived {
                received = nextReceived
            }
            if let fetched = try? await calls.apiClient.sentMessages() {
                let nextSent = fetched.map { SentSMS(phone: $0.phone, content: $0.content, sentAt: $0.sentAt) }
                if sent != nextSent {
                    sent = nextSent
                }
            }
            // First run only: mark whatever was already in the inbox as read.
            // Do NOT re-run when marks is an empty dict (e.g. initially empty inbox),
            // otherwise the very first incoming SMS would be marked read immediately.
            if SMSReadMarks.get() == nil {
                SMSReadMarks.markAll(Array(Set(received.map { smsThreadKey($0.sender) })))
                readMarks = SMSReadMarks.get() ?? [:]
            }
            if selected == nil, let first = conversations.first {
                selected = first.sender
            }
            if let selected {
                SMSReadMarks.mark(smsThreadKey(selected))
                readMarks = SMSReadMarks.get() ?? [:]
            }
            self.error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func clearModuleSMS() async {
        do {
            try await calls.apiClient.clearModuleSMS()
            self.error = nil
            received = []
            selected = nil
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func send(to sender: String, content: String) async -> Bool {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            let module = latestReceived(forKey: smsThreadKey(sender))?.moduleID
            _ = try await calls.apiClient.sendSMS(to: sender, message: trimmed, module: module)
            sent.append(SentSMS(phone: sender, content: trimmed, sentAt: Date()))
            self.error = nil
            Toast.shared.show(L10n.t("短信已发送"), .success)
            return true
        } catch {
            self.error = error.localizedDescription
            Toast.shared.show(error.localizedDescription, .failure)
            return false
        }
    }
}


/// 新短信（iMessage 风格）：取消 / 新信息 / 发送导航，收件人支持从通讯录直接选取
private struct ComposeMessageView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var contacts: ContactStore
    @State private var recipient: String
    @AppStorage("dialCountry") private var dialCountry = "CN"
    @State private var pickingCountry = false
    @State private var content = ""
    @State private var sending = false
    @State private var errorText: String?
    @State private var showingContacts = false
    @State private var contactSearch = ""
    @State private var phoneChooser: ContactStore.Contact?
    let onSend: (String, String) -> Void
    let onClose: () -> Void

    init(
        initialRecipient: String = "",
        onSend: @escaping (String, String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self._recipient = State(initialValue: initialRecipient)
        self.onSend = onSend
        self.onClose = onClose
    }

    private var suggestions: [ContactStore.Contact] {
        let query = recipient.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let lowered = query.lowercased()
        return Array(
            contacts.contacts.filter { contact in
                contact.name.lowercased().contains(lowered)
                    || contact.phones.contains { $0.lowercased().contains(lowered) || $0.hasSuffix(lowered) }
            }.prefix(5)
        )
    }

    private var filteredContacts: [ContactStore.Contact] {
        let query = contactSearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return contacts.contacts }
        let lowered = query.lowercased()
        return contacts.contacts.filter {
            $0.name.lowercased().contains(lowered)
                || $0.phones.contains { $0.contains(lowered) }
        }
    }

    private var canSend: Bool {
        !recipient.trimmingCharacters(in: .whitespaces).isEmpty
            && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !sending
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部导航：取消 / 新信息 / 发送（仿 iMessage）
            HStack(spacing: 12) {
                Button(L10n.t("取消")) {
                    onClose()
                }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color.accentColor)
                Spacer()
                Text(L10n.t("新信息"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(L10n.t("发送")) {
                    Task { await sendNow() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .disabled(!canSend)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // 收件人行：+ 通讯录 / 收件人 / 输入框
            HStack(spacing: 8) {
                Button {
                    showingContacts = true
                    contactSearch = ""
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help(L10n.t("从通讯录选择"))
                Text(L10n.t("收件人："))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .layoutPriority(0)
                Button {
                    pickingCountry = true
                } label: {
                    HStack(spacing: 3) {
                        if let country = DialCountry.find(dialCountry) {
                            Text(country.flag + " +" + country.code)
                        } else {
                            Text(L10n.t("不加国家码"))
                        }
                        Image(systemName: "chevron.down").font(.system(size: 8))
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help(L10n.t("对方号码所在的国家/地区"))
                .sheet(isPresented: $pickingCountry) {
                    DialCountryPicker(selection: $dialCountry)
                }
                TextField(L10n.t("输入号码或姓名"), text: $recipient)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            if sendTarget != recipient.trimmingCharacters(in: .whitespaces) {
                Text(L10n.t("将发送到 ") + sendTarget)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            if !suggestions.isEmpty {
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions) { contact in
                            Button {
                                recipient = contact.phones.first ?? contact.name
                            } label: {
                                HStack(spacing: 6) {
                                    ContactAvatarView(photoData: contact.photoData, name: contact.name, size: 20)
                                    Text(contact.name)
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                    Text(contact.phones.first ?? "")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            Divider()

            // 中间对话内容区：新信息时留空（仿 iMessage）
            Spacer(minLength: 0)

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            Divider()

            // 底部输入栏：圆角输入框 + 蓝色圆形发送键（仿 iMessage）
            VStack(spacing: 4) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(L10n.t("短信内容"), text: $content, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .lineLimit(1...4)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .onSubmit {
                            Task { await sendNow() }
                        }
                    Button {
                        Task { await sendNow() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(canSend ? Color.accentColor : Color.secondary.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help(L10n.t("发送"))
                }
                Text(L10n.t("短信将通过 4G 模块发送"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .frame(width: 400, height: 440)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(PhoneStyle.appBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.white.opacity(0.4), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 10)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(24)
        .overlay {
            if showingContacts {
                contactPicker
            }
        }
    }

    /// 通讯录选择器（仿 iMessage「+」弹层）：搜索 + 列表，选中后填入收件人
    private var contactPicker: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture { closeContactPicker() }
            VStack(spacing: 0) {
                if let chooser = phoneChooser {
                    phoneChooserList(chooser)
                } else {
                    HStack(spacing: 8) {
                        Text(L10n.t("通讯录"))
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        if contacts.contacts.isEmpty && contacts.isAuthorized {
                            Button(L10n.t("刷新")) {
                                Task { await contacts.load() }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                        }
                        Button {
                            closeContactPicker()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    Divider()
                    HStack {
                        Spacer(minLength: 0)
                        ContactSearchField(placeholder: L10n.t("搜索姓名或号码"), text: $contactSearch)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider()
                    if !contacts.isAuthorized {
                        Spacer()
                        VStack(spacing: 8) {
                            Text(L10n.t("需要访问通讯录才能选择联系人"))
                                .font(.body)
                                .foregroundStyle(.secondary)
                            Button(L10n.t("授权访问通讯录")) {
                                Task { await contacts.requestAccess() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }
                        Spacer()
                    } else if filteredContacts.isEmpty {
                        Spacer()
                        Text(contacts.contacts.isEmpty ? L10n.t("通讯录为空") : L10n.t("没有匹配的联系人"))
                            .font(.body)
                            .foregroundStyle(.secondary)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(filteredContacts) { contact in
                                    Button {
                                        pickContact(contact)
                                    } label: {
                                        HStack(spacing: 10) {
                                            ContactAvatarView(photoData: contact.photoData, name: contact.name, size: 32)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(contact.name)
                                                    .font(.system(size: 13, weight: .medium))
                                                Text(contact.phones.first ?? "")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if contact.phones.count > 1 {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Divider().padding(.leading, 56)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .frame(width: 360, height: 400)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PhoneStyle.appBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 20, x: 0, y: 8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .transition(.opacity)
    }

    private func phoneChooserList(_ contact: ContactStore.Contact) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    phoneChooser = nil
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                Text(contact.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    closeContactPicker()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(contact.phones.enumerated()), id: \.offset) { index, phone in
                        Button {
                            recipient = phone
                            closeContactPicker()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "iphone")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 32, height: 32)
                                    .background(Circle().fill(Color.accentColor.opacity(0.12)))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(phone)
                                        .font(.system(size: 13, weight: .medium))
                                    Text(L10n.t("手机"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < contact.phones.count - 1 {
                            Divider().padding(.leading, 56)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func pickContact(_ contact: ContactStore.Contact) {
        if contact.phones.count == 1 {
            recipient = contact.phones[0]
            closeContactPicker()
        } else {
            phoneChooser = contact
        }
    }

    private func closeContactPicker() {
        showingContacts = false
        phoneChooser = nil
        contactSearch = ""
    }

    /// A typed number gets the chosen country's code, like the dial pad.
    private var sendTarget: String {
        let typed = recipient.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed.allSatisfy({ "0123456789+-() ".contains($0) }) else { return typed }
        return DialCountry.international(typed, country: dialCountry)
    }

    private func sendNow() async {
        let phone = sendTarget
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phone.isEmpty, !text.isEmpty else { return }
        sending = true
        defer { sending = false }
        do {
            _ = try await calls.apiClient.sendSMS(to: phone, message: text)
            onSend(phone, text)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct ConversationRow: View {
    @EnvironmentObject private var contacts: ContactStore
    let conversation: Conversation
    var selected = false

    private var preview: String {
        guard let code = conversation.code else { return conversation.lastContent }
        return L10n.t("验证码") + " " + code + " · " + conversation.lastContent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if conversation.unread && !selected {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                }
                Text(contacts.displayName(for: conversation.sender))
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(1)
                if let module = conversation.module {
                    Text(module).font(.caption2.weight(.medium))
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background((selected ? Color.white : Color.secondary).opacity(selected ? 0.2 : 0.12), in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(smsListTime(conversation.lastTime))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
            Text(preview)
                .font(.system(size: 13))
                .foregroundStyle(selected ? Color.white.opacity(0.9) : .secondary)
                .lineLimit(1)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

/// The code in a big colored pill; one click copies it.
private struct CodeChip: View {
    let code: String

    var body: some View {
        Button {
            copySMSCode(code)
        } label: {
            HStack(spacing: 4) {
                Text(code).font(.system(size: 14, weight: .bold, design: .monospaced))
                Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.orange.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.t("复制验证码"))
    }
}

private struct ThreadView: View {
    @EnvironmentObject private var contacts: ContactStore
    let sender: String
    let module: String?
    let telegramOn: Bool
    let items: [ThreadItem]
    let onSend: (String, String) async -> Bool
    @State private var draft = ""
    @State private var sending = false

    /// The newest received message, when it carries a code: shown big on top.
    private var codeItem: (id: String, code: String)? {
        guard let last = items.last(where: { !$0.isSent }),
              case let .received(message) = last,
              let code = message.code, !code.isEmpty else { return nil }
        return (last.id, code)
    }

    private var name: String { contacts.displayName(for: sender) }

    private var subtitle: String {
        var parts: [String] = []
        if name != sender { parts.append(sender) }
        if let module { parts.append(module) }
        return parts.joined(separator: " · ")
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                if telegramOn {
                    Text(L10n.t("Telegram 双向转发中"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.green)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.green.opacity(0.13), in: Capsule())
                        .help(L10n.t("新短信会推送到 Telegram，在 Telegram 里直接回复就能从这张卡回短信"))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 3) {
                        if let codeItem {
                            CodeCard(code: codeItem.code)
                                .padding(.bottom, 10)
                        }
                        LazyVStack(spacing: 3) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                if index == 0 || item.date.timeIntervalSince(items[index - 1].date) > 15 * 60 {
                                    Text(smsThreadTime(item.date))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.top, index == 0 ? 4 : 14)
                                        .padding(.bottom, 4)
                                }
                                MessageBubble(item: item, showCode: item.id != codeItem?.id)
                                    .id(item.id)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: items.count) { _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }

            Divider()

            HStack(alignment: .bottom, spacing: 10) {
                TextField(placeholder, text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .lineLimit(1...5)
                    .onSubmit { send() }
                Button(action: send) {
                    Group {
                        if sending {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Text(L10n.t("发送"))
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 44)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(canSend || sending ? Color.accentColor : Color.secondary.opacity(0.35))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help(L10n.t("发送（⌘↩）"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var placeholder: String {
        if let module {
            return L10n.f("直接输入文字，通过 %@ 回复 %@…", module, name)
        }
        return L10n.f("直接输入文字，回复 %@…", name)
    }

    private func send() {
        let content = draft
        guard !sending, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sending = true
        Task {
            let ok = await onSend(sender, content)
            if ok {
                draft = ""
            }
            sending = false
        }
    }
}

/// The newest code of a conversation, big, with a copy button.
private struct CodeCard: View {
    let code: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("自动识别验证码"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text(code)
                    .font(.system(size: 32, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .kerning(3)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button {
                copySMSCode(code)
            } label: {
                Text(L10n.t("一键复制"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension Color {
    /// The green of an SMS bubble on a phone.
    static let smsGreen = Color(red: 0.204, green: 0.780, blue: 0.349)
    /// Received bubble gray, light and dark.
    static let smsGray = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.149, green: 0.149, blue: 0.161, alpha: 1)
            : NSColor(srgbRed: 0.914, green: 0.914, blue: 0.922, alpha: 1)
    })
}

/// iMessage 风格气泡：主体圆角矩形 + 底部小尾巴连成一个整体，
/// 尾巴一侧的圆角被替换为尖角，再由三角形尾巴自然衔接，不留缝隙。
private struct MessageBubbleShape: Shape {
    let sent: Bool

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 18
        let tail: CGFloat = 12      // 尾巴沿边收拢的长度
        let tip: CGFloat = 4        // 尾巴尖端超出气泡主体的距离
        let w = rect.width
        let h = rect.height
        var path = Path()

        if sent {
            // 尾巴在右下角
            path.move(to: CGPoint(x: radius, y: 0))
            path.addLine(to: CGPoint(x: w - radius, y: 0))
            path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: radius), radius: radius)
            path.addLine(to: CGPoint(x: w, y: h - tail))
            path.addLine(to: CGPoint(x: w + tip, y: h + tip))       // 尾巴尖端
            path.addLine(to: CGPoint(x: w - tail, y: h))
            path.addLine(to: CGPoint(x: radius, y: h))
            path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - radius), radius: radius)
            path.addLine(to: CGPoint(x: 0, y: radius))
            path.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: radius, y: 0), radius: radius)
        } else {
            // 尾巴在左下角（镜像）
            path.move(to: CGPoint(x: w - radius, y: 0))
            path.addLine(to: CGPoint(x: radius, y: 0))
            path.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: 0, y: radius), radius: radius)
            path.addLine(to: CGPoint(x: 0, y: h - tail))
            path.addLine(to: CGPoint(x: -tip, y: h + tip))          // 尾巴尖端
            path.addLine(to: CGPoint(x: tail, y: h))
            path.addLine(to: CGPoint(x: w - radius, y: h))
            path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w, y: h - radius), radius: radius)
            path.addLine(to: CGPoint(x: w, y: radius))
            path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w - radius, y: 0), radius: radius)
        }
        path.closeSubpath()
        return path
    }
}

private struct MessageBubble: View {
    let item: ThreadItem
    var showCode = true

    private var code: String? {
        if case let .received(message) = item, let code = message.code, !code.isEmpty { return code }
        return nil
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if item.isSent { Spacer(minLength: 60) }
            VStack(alignment: item.isSent ? .trailing : .leading, spacing: 4) {
                Text(item.isSent ? AttributedString(item.content) : smsCodeHighlighted(item.content, code: code, color: .orange))
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(
                        MessageBubbleShape(sent: item.isSent)
                            .fill(item.isSent ? Color.smsGreen : Color.smsGray)
                    )
                    .foregroundStyle(item.isSent ? Color.white : Color.primary)
                    .help(smsThreadTime(item.date))
                if showCode, let code {
                    CodeChip(code: code)
                }
            }
            if !item.isSent { Spacer(minLength: 60) }
        }
        .padding(.vertical, 2)
    }
}

/// List time like a phone: time today, 昨天, weekday this week, else date.
@MainActor
private func smsListTime(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) || calendar.isDateInYesterday(date) {
        return smsThreadTime(date)
    }
    if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
        let f = L10n.effectiveLanguage == .en ? PhoneDateFormat.smsWeekdayEN : PhoneDateFormat.smsWeekdayZH
        return f.string(from: date)
    }
    return PhoneDateFormat.smsShortDate.string(from: date)
}

/// Thread separator time: "今天 15:59", "昨天 14:05", "11月25日 周二 09:07".
@MainActor
private func smsThreadTime(_ date: Date) -> String {
    let calendar = Calendar.current
    let isEN = L10n.effectiveLanguage == .en
    let time = PhoneDateFormat.recentsTime.string(from: date)
    if calendar.isDateInToday(date) { return (isEN ? "Today " : "今天 ") + time }
    if calendar.isDateInYesterday(date) { return (isEN ? "Yesterday " : "昨天 ") + time }
    return (isEN ? PhoneDateFormat.smsThreadEN : PhoneDateFormat.smsThreadZH).string(from: date)
}

// MARK: - 通讯录

/// 通讯录搜索框：窄而高，带放大镜图标
private struct ContactSearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 9)
        .frame(width: 250, height: 34)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
    }
}

/// 联系人头像：有照片显示照片（使用缓存避免反复解码），否则显示首字母圆形占位
struct ContactAvatarView: View {
    let photoData: Data?
    let name: String
    var size: CGFloat = 36

    var body: some View {
        if let image = ContactAvatarCache.image(for: photoData) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            Circle()
                .fill(Color.accentColor.opacity(0.14))
                .frame(width: size, height: size)
                .overlay {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
        }
    }
}

private struct ContactsView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var contacts: ContactStore
    let onComposeSMS: (String) -> Void
    @State private var search = ""
    @State private var selected: ContactStore.Contact?
    @State private var refreshing = false

    private var filtered: [ContactStore.Contact] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return contacts.contacts }
        return contacts.contacts.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.phones.contains { $0.contains(query) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("通讯录"))
                    .font(.title3.weight(.semibold))
                Spacer()
                if contacts.isAuthorized {
                    Text(L10n.f("%@ 位联系人", String(contacts.contacts.count)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { await refresh() }
                } label: {
                    if refreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                    }
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .help(L10n.t("刷新同步本机通讯录"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Text(L10n.t("刷新自动同步系统通讯录"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)

            Divider()

            if let selected {
                ContactDetailView(contact: selected, onBack: { self.selected = nil }, onComposeSMS: onComposeSMS)
            } else if !contacts.isAuthorized {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text(L10n.t("需要访问通讯录才能显示联系人姓名"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                    if let error = contacts.authError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button(L10n.t("授权访问通讯录")) {
                        Task { await contacts.requestAccess() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
                Spacer()
            } else {
                HStack {
                    Spacer(minLength: 0)
                    ContactSearchField(placeholder: L10n.t("搜索姓名或号码"), text: $search)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                if filtered.isEmpty {
                    Spacer()
                    Text(contacts.contacts.isEmpty ? L10n.t("通讯录为空") : L10n.t("没有匹配的联系人"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filtered) { contact in
                                Button {
                                    selected = contact
                                } label: {
                                    HStack(spacing: 10) {
                                        ContactAvatarView(photoData: contact.photoData, name: contact.name, size: 36)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(contact.name)
                                                .font(.body.weight(.medium))
                                            Text(contact.phones.first ?? "")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .modifier(PhoneCard())
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        if !contacts.isAuthorized {
            await contacts.requestAccess()
        } else {
            await contacts.load()
        }
    }
}

// MARK: - 联系人详情

private struct ContactDetailView: View {
    @EnvironmentObject private var calls: CallCenter
    let contact: ContactStore.Contact
    let onBack: () -> Void
    let onComposeSMS: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                    Text(L10n.t("通讯录"))
                        .font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 8) {
                        ContactAvatarView(photoData: contact.photoData, name: contact.name, size: 76)
                        Text(contact.name)
                            .font(.system(size: 18, weight: .semibold))
                    }
                    .padding(.top, 16)

                    VStack(spacing: 0) {
                        ForEach(Array(contact.phones.enumerated()), id: \.offset) { index, phone in
                            HStack(spacing: 12) {
                                Button {
                                    calls.dialNumber(phone)
                                } label: {
                                    Image(systemName: "phone.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(PhoneStyle.green))
                                }
                                .buttonStyle(.plain)
                                .help(L10n.f("呼叫 %@", phone))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(phone)
                                        .font(.system(size: 14, weight: .medium))
                                    Text(L10n.t("手机"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()

                                Button {
                                    onComposeSMS(phone)
                                } label: {
                                    Image(systemName: "message.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(Color.accentColor))
                                }
                                .buttonStyle(.plain)
                                .help(L10n.f("发短信给 %@", phone))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            if index < contact.phones.count - 1 {
                                Divider().padding(.leading, 60)
                            }
                        }
                    }
                    .modifier(PhoneCard())

                    if !contact.emails.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(contact.emails.enumerated()), id: \.offset) { index, email in
                                HStack(spacing: 12) {
                                    Image(systemName: "envelope.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(Color.accentColor))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(email)
                                            .font(.system(size: 14, weight: .medium))
                                            .lineLimit(1)
                                        Text(L10n.t("邮箱"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                if index < contact.emails.count - 1 {
                                    Divider().padding(.leading, 60)
                                }
                            }
                        }
                        .modifier(PhoneCard())
                    }

                }
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 通用卡片统一行：左侧固定宽标题列，右侧内容列对齐
private struct GeneralRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 80, alignment: .leading)
            Spacer(minLength: 8)
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - 设置（铃声）

private struct SettingsView: View {
    @EnvironmentObject private var ringtones: RingtoneStore
    @EnvironmentObject private var settings: AppSettings
    @State private var showQuitConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("设置"))
                    .font(.title3.weight(.semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MoreSectionTitle("macOS 通知中心")
                    SystemNotificationSettings().modifier(PhoneCard())
                    MoreSectionTitle("短信转发")
                    SMSForwardPanel().modifier(PhoneCard())
                    MoreSectionTitle("呼叫转移")
                    CallForwardPanel().modifier(PhoneCard())
                    MoreSectionTitle("SIM 保号")
                    SIMKeepAlivePanel().modifier(PhoneCard())
                    MoreSectionTitle("多模块代理")
                    FleetModeSettings().modifier(PhoneCard())

                    MoreSectionTitle(L10n.t("状态"))
                    DeviceStatusCard()

                    MoreSectionTitle("AI 通话助手")
                    AICallSettingsCard().modifier(PhoneCard())

                    MoreSectionTitle("通话支持")
                    ModuleSetupCard()

                    MoreSectionTitle("语音运行时")
                    VoiceRuntimeCard()

                    MoreSectionTitle(L10n.t("通用"))
                    VStack(spacing: 0) {
                        GeneralRow(title: L10n.t("外观")) {
                            Picker("", selection: $settings.appearance) {
                                ForEach(AppAppearance.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 190)
                        }
                        Divider().padding(.leading, 14)
                        GeneralRow(title: L10n.t("语言")) {
                            Picker("", selection: $settings.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 190)
                        }
                        Divider().padding(.leading, 14)
                        RingtoneDropdown()
                    }
                    .modifier(PhoneCard())

                    MoreSectionTitle(L10n.t("服务控制"))
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Button(role: .destructive) {
                                showQuitConfirm = true
                            } label: {
                                Label(L10n.t("完全退出"), systemImage: "power")
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.regular)
                            Text(L10n.t("停止 4G 后台、短信守护与通知服务"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .modifier(PhoneCard())
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(L10n.t("确认完全退出？"), isPresented: $showQuitConfirm) {
            Button(L10n.t("退出"), role: .destructive) {
                quitAllServices()
            }
            Button(L10n.t("取消"), role: .cancel) {}
        } message: {
            Text(L10n.t("将停止 DJOneHub 后台服务、WiFi/短信守护与本通知程序；需要时请重新运行本应用恢复。"))
        }
    }

    private func quitAllServices() {
        NotificationCenter.default.post(
            name: Notification.Name("DJOneHubQuitRequested"),
            object: nil,
            userInfo: ["confirmed": true]
        )
    }
}

private struct ModuleSetupCard: View {
    @State private var status: ModuleSetupStatus?
    @State private var isLoading = false
    @State private var showConfirm = false
    @State private var errorText: String?
    @State private var activeTask: Task<Void, Never>?
    private var api: DJOneHubAPI { DJOneHubAPI.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(status?.summary ?? "正在检查模块状态")
                        .font(.footnote.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            if status?.canInitialize == true {
                Button {
                    showConfirm = true
                } label: {
                    Label("启用通话支持", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isLoading)
            }
            if let backup = status?.backupPath, !backup.isEmpty {
                Text("已备份原始模块配置")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .modifier(PhoneCard())
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            refresh()
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
        .alert("启用通话支持？", isPresented: $showConfirm) {
            Button("启用", role: .destructive) { initialize() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("兼容原始模块、旧 UAC 配置及其他工具留下的完整 USB 配置。将先备份当前配置，再补齐通话所需接口并重启模块；过程中 4G 会短暂断开。验证失败会自动恢复原始配置，并显示具体原因。")
        }
    }

    private var icon: String {
        switch status?.state {
        case "ready": return "checkmark.circle.fill"
        case "needs_initialization": return "sparkles"
        case "initializing", "restarting", "verifying", "reconnecting": return "arrow.triangle.2.circlepath"
        case "failed", "unsupported": return "exclamationmark.triangle.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var tint: Color {
        switch status?.state {
        case "ready": return .green
        case "failed", "unsupported": return .orange
        default: return .accentColor
        }
    }

    private var detail: String {
        if let detail = status?.detail, !detail.isEmpty { return detail }
        return "新模块只需初始化一次；之后直接插入即可使用。"
    }

    private func refresh() {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        activeTask?.cancel()
        activeTask = Task {
            do {
                let next = try await api.moduleSetupStatus()
                guard !Task.isCancelled else { isLoading = false; return }
                let pending = isModuleSetupPending(next.state)
                status = next
                isLoading = pending
                if pending {
                    await waitForModuleSetupCompletion()
                }
            } catch {
                guard !Task.isCancelled else { isLoading = false; return }
                errorText = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func initialize() {
        isLoading = true
        errorText = nil
        activeTask?.cancel()
        activeTask = Task {
            do {
                let next = try await api.initializeModule()
                guard !Task.isCancelled else { isLoading = false; return }
                status = next
            } catch {
                guard !Task.isCancelled else { isLoading = false; return }
                // A module reboot can close the local request while the
                // accepted setup continues. Inspect its state before calling
                // that a failure, so the UI never encourages a duplicate
                // initialization write.
                let recovered = try? await api.moduleSetupStatus()
                guard !Task.isCancelled else { isLoading = false; return }
                if let recovered, isModuleSetupPending(recovered.state) {
                    status = recovered
                } else {
                    status = recovered
                    errorText = error.localizedDescription
                    isLoading = false
                    return
                }
            }
            await waitForModuleSetupCompletion()
        }
    }

    private func waitForModuleSetupCompletion() async {
        // The module restart normally completes within a minute. During that
        // interval keep the action disabled and render the server state rather
        // than a client-side timeout.
        for _ in 0..<50 {
            guard !Task.isCancelled else { isLoading = false; return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { isLoading = false; return }
            guard let next = try? await api.moduleSetupStatus() else { continue }
            guard !Task.isCancelled else { isLoading = false; return }
            status = next
            if !isModuleSetupPending(next.state) {
                isLoading = false
                return
            }
        }
        guard !Task.isCancelled else { isLoading = false; return }
        isLoading = false
        errorText = "模块仍在重新连接，请点击刷新查看状态。"
    }

    private func isModuleSetupPending(_ state: String) -> Bool {
        ["initializing", "restarting", "verifying", "reconnecting"].contains(state)
    }
}

private struct VoiceRuntimeCard: View {
    @State private var status: VoiceRuntimeStatus?
    @State private var isLoading = false
    @State private var showConfirm = false
    @State private var errorText: String?
    @State private var activeTask: Task<Void, Never>?
    private var api: DJOneHubAPI { DJOneHubAPI.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: status?.runtimeInstalled == true ? "waveform.circle.fill" : "arrow.down.circle")
                    .foregroundStyle(status?.runtimeInstalled == true ? .green : .accentColor)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(status?.runtimeInstalled == true ? "语音运行时已就绪" : "尚未安装语音运行时")
                        .font(.footnote.weight(.semibold))
                    Text(status?.runtimeDetail ?? "首次确认后从上游固定版本下载并校验，下载可能需要数分钟；模块重启后将从本机缓存自动恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            if status?.runtimeInstalled != true {
                Button { showConfirm = true } label: {
                    Label("确认并启用通话", systemImage: "phone.badge.checkmark")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isLoading)
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .modifier(PhoneCard())
        .task {
            guard !DJOneHubAPI.reviewSafe else { return }
            refresh()
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
        .alert("下载并启用语音运行时？", isPresented: $showConfirm) {
            Button("确认并启用", role: .destructive) { provision() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从 MaVo 官方固定版本直接下载模块侧语音运行时，校验 SHA-256 后保存到本机。DJOneHub 不随 App 分发该运行时。首次通话时会临时部署到当前模块；不刷写固件。")
        }
    }

    private func refresh() {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        activeTask?.cancel()
        activeTask = Task {
            do {
                let next = try await api.voiceRuntimeStatus()
                guard !Task.isCancelled else { isLoading = false; return }
                status = next
                isLoading = false
            } catch {
                guard !Task.isCancelled else { isLoading = false; return }
                errorText = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func provision() {
        isLoading = true
        errorText = nil
        activeTask?.cancel()
        activeTask = Task {
            do {
                let next = try await api.provisionVoiceRuntime()
                guard !Task.isCancelled else { isLoading = false; return }
                status = next
                isLoading = false
            } catch {
                guard !Task.isCancelled else { isLoading = false; return }
                let message: String
                if (error as? URLError)?.code == .timedOut {
                    message = "语音运行时下载超过 3 分钟未完成，请检查网络后重试。"
                } else {
                    message = error.localizedDescription
                }
                errorText = message
                isLoading = false
            }
        }
    }
}

private struct RingtoneDropdown: View {
    @EnvironmentObject private var ringtones: RingtoneStore
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Text(L10n.t("来电铃声"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 80, alignment: .leading)
                    Spacer(minLength: 8)
                    Text(ringtones.selected?.name ?? L10n.t("默认"))
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().padding(.leading, 40)
                ForEach(ringtones.all) { ringtone in
                    RingtoneRow(ringtone: ringtone)
                        .padding(.horizontal, 14)
                    Divider().padding(.leading, 40)
                }
                HStack(spacing: 8) {
                    Button {
                        ringtones.pickAndAdd()
                    } label: {
                        Label(L10n.t("添加铃声"), systemImage: "plus.circle")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button {
                        ringtones.revealFolder()
                    } label: {
                        Label(L10n.t("打开铃声文件夹"), systemImage: "folder")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Text(L10n.t("支持 aiff / wav / mp3 / m4a，放入铃声文件夹后自动出现"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
    }
}

private struct RingtoneRow: View {
    @EnvironmentObject private var ringtones: RingtoneStore
    let ringtone: Ringtone

    var body: some View {
        HStack(spacing: 10) {
            Button {
                ringtones.select(ringtone)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: ringtones.selectedID == ringtone.id ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(ringtones.selectedID == ringtone.id ? Color.accentColor : Color.secondary)
                    Text(ringtone.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                ringtones.preview(ringtone)
            } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.t("试听"))
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 通话录音数据模型

private struct RecordingFile: Identifiable, Sendable {
    let id: String
    let url: URL
    let size: Int64
    let date: Date
}

// MARK: - 通话界面

struct CallActiveView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var ai: AICallAssistant
    @EnvironmentObject private var contacts: ContactStore
    let call: CallRecord
    @State private var showKeypad = false

    private var ringing: Bool {
        call.state == "incoming" || call.state == "waiting"
    }

    private var inCall: Bool {
        ["active", "dialing", "alerting", "held"].contains(call.state)
    }

    private var statusText: String {
        switch call.state {
        case "incoming": return L10n.t("来电…")
        case "waiting": return L10n.t("等待接听…")
        case "active": return L10n.t("通话中")
        case "dialing": return L10n.t("正在拨号…")
        case "alerting": return L10n.t("等待对方接听…")
        case "held": return L10n.t("通话保持")
        default: return L10n.t("通话状态")
        }
    }

    private func durationText(at now: Date) -> String {
        let seconds = Int(calls.callDuration(now: now))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    private var showAIWorkspace: Bool {
        ai.isOn || !ai.captions.isEmpty || ai.liveSummary != nil || ai.summary != nil
    }

    var body: some View {
        VStack(spacing: showAIWorkspace ? 12 : 18) {
            if showAIWorkspace {
                // Compact top header leaves full room for live bilingual chat + rolling summary
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 42, height: 42)
                        Image(systemName: "person.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.primary.opacity(0.85))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(contacts.displayName(for: call.number))
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        Text(statusText + (call.moduleName.map { " · " + $0 } ?? ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let warning = call.audioWarning, !warning.isEmpty {
                        Label(L10n.t(warning), systemImage: "speaker.slash.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    if inCall {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(durationText(at: context.date))
                                .font(.title2.weight(.light).monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                    }
                }
                .padding(.horizontal, 4)

                AICallWorkspaceView(connected: call.state == "active")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 96, height: 96)
                    Image(systemName: "person.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.primary.opacity(0.85))
                }
                Text(contacts.displayName(for: call.number))
                    .font(.system(size: 30, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.primary)
                Text(statusText + (call.moduleName.map { " · " + $0 } ?? ""))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                if let warning = call.audioWarning, !warning.isEmpty {
                    Label(L10n.t(warning), systemImage: "speaker.slash.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                }
                if inCall {
                    AICallPanel(connected: call.state == "active")
                        .padding(.top, 4)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(durationText(at: context.date))
                            .font(.system(size: 42, weight: .light, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .padding(.top, 6)
                    }
                }
                Spacer()
            }

            if !ringing && showKeypad {
                dtmfKeypad
                    .padding(.bottom, 6)
            }

            if ringing {
                HStack(spacing: 44) {
                    CallRoundButton(icon: "phone.down.fill", tint: .red, label: L10n.t("拒接"), filled: true) {
                        calls.reject()
                    }
                    if call.audioWarning == nil {
                        CallRoundButton(icon: "sparkles", tint: .purple, label: L10n.t("让 AI 接"), filled: true) {
                            calls.answerWithAI()
                        }
                    }
                    CallRoundButton(icon: "phone.fill", tint: PhoneStyle.green, label: L10n.t("接听"), filled: true) {
                        calls.answer()
                    }
                }
            } else {
                HStack(spacing: 14) {
                    CallRoundButton(
                        icon: calls.isMuted ? "mic.slash.fill" : "mic.fill",
                        tint: calls.isMuted ? PhoneStyle.green : Color.primary,
                        label: calls.isMuted ? L10n.t("取消静音") : L10n.t("静音")
                    ) {
                        calls.toggleMute()
                    }
                    CallRoundButton(
                        icon: calls.isRecording ? "stop.circle.fill" : "record.circle",
                        tint: calls.isRecording ? Color.red : Color.primary,
                        label: calls.isRecording ? L10n.t("停止录音") : L10n.t("录音")
                    ) {
                        calls.toggleRecording()
                    }
                    CallRoundButton(icon: "phone.down.fill", tint: .red, label: L10n.t("挂断"), filled: true) {
                        calls.hangup()
                    }
                    CallRoundButton(icon: "number", tint: showKeypad ? PhoneStyle.green : Color.primary, label: L10n.t("键盘")) {
                        showKeypad.toggle()
                    }
                    if ai.isOn {
                        CallRoundButton(
                            icon: "person.wave.2.fill",
                            tint: PhoneStyle.green,
                            label: "我来接",
                            filled: true
                        ) {
                            calls.aiTakeOver()
                        }
                    }
                }
            }
        }
        .padding(showAIWorkspace ? 16 : 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhoneStyle.appBackground)
    }

    /// 通话中 DTMF 键盘：点按数字直接发送双音多频到运营商线路
    private var dtmfKeypad: some View {
        VStack(spacing: 10) {
            ForEach(["123", "456", "789", "*0#"], id: \.self) { row in
                HStack(spacing: 26) {
                    ForEach(Array(row), id: \.self) { ch in
                        Button {
                            calls.sendDTMF(String(ch))
                        } label: {
                            Text(String(ch))
                                .font(.system(size: 26, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary)
                                .frame(width: 54, height: 54)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct CallRoundButton: View {
    let icon: String
    let tint: Color
    let label: String
    var filled = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                ZStack {
                    Circle()
                        .fill(filled ? tint : tint.opacity(0.18))
                        .frame(width: 54, height: 54)
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(filled ? Color.white : tint)
                }
            }
            .buttonStyle(.plain)
            Text(label)
                .font(.caption)
                .foregroundStyle(.primary.opacity(0.85))
        }
    }
}

/// 多模块时左上角的模块切换：各页面都针对这里选中的模块。
struct ModuleSwitcher: View {
    @EnvironmentObject private var proxy: ProxyCenter

    var body: some View {
        Menu {
            ForEach(proxy.modules) { module in
                Button {
                    proxy.select(module.id)
                } label: {
                    Text(module.name + " · " + Self.state(module))
                }
                .disabled(!module.connected)
            }
        } label: {
            HStack(spacing: 8) {
                Circle().fill(proxy.selected?.connected == true ? Color.green : Color.secondary).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(proxy.selected?.name ?? "选择模块").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text("\(proxy.modules.filter(\.connected).count) 个模块已连接 · 点此切换").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    static func state(_ module: FleetModule) -> String {
        if !module.connected { return "未连接" }
        if module.needsConfirmation { return "需确认绑定" }
        if let ip = module.proxy?.publicIP, !ip.isEmpty { return ip }
        return "已连接"
    }
}
