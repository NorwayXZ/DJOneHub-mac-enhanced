import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Dial with AI

/// Before dialing: tell the AI what you want, it makes the call.
struct AIDialSheet: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var aiSettings: AICallSettings
    @Environment(\.dismiss) private var dismiss
    let number: String
    @State private var goal = ""
    @State private var languageID = "English"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("AI 替你打电话", systemImage: "sparkles")
                .font(.title3.weight(.semibold))
            Text("拨打 \(number)。AI 会用对方的语言跟他聊，你在屏幕上看中文字幕和实时概要，随时可以点“我来接”。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("你要办的事（用中文写清楚）")
                .font(.headline)
            TextEditor(text: $goal)
                .font(.body)
                .frame(height: 110)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                .overlay(alignment: .topLeading) {
                    if goal.isEmpty {
                        Text("例如：问这家供应商 500 件的报价和交期，报我们公司名，留这个号码。")
                            .foregroundStyle(.tertiary)
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
            Picker("先用哪种语言开口", selection: $languageID) {
                ForEach(CallLanguage.all) { Text($0.name).tag($0.id) }
            }
            if !aiSettings.isConfigured {
                Label("先到 设置 › AI 通话助手 填 API Key", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button {
                    calls.dialWithAI(number, goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                                     language: CallLanguage.find(languageID))
                    dismiss()
                } label: {
                    Label("让 AI 拨打", systemImage: "phone.fill")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !aiSettings.isConfigured)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { languageID = CallLanguage.preferred(for: number).id }
    }
}

/// During a call: what should the AI say for you.
struct AIGoalSheet: View {
    @EnvironmentObject private var calls: CallCenter
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("让 AI 接着替你说", systemImage: "sparkles")
                .font(.title3.weight(.semibold))
            Text("用中文写下这通电话要办成什么。AI 会接过话头，你听得到双方，随时点“我来接”。")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $goal)
                .frame(height: 100)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("开始") {
                    calls.startAIAgent(goal: goal.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - Compact launch panel (shown before AI is turned on)

struct AICallPanel: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var ai: AICallAssistant
    @EnvironmentObject private var aiSettings: AICallSettings
    let connected: Bool
    @State private var askingGoal = false

    var body: some View {
        VStack(spacing: 10) {
            if let error = ai.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            if let prev = ai.previousCall {
                PreviousCallBanner(record: prev)
                    .frame(maxWidth: 480)
            }

            // Always show which model/pipeline will run when AI starts
            HStack(spacing: 6) {
                Circle()
                    .fill(aiSettings.activeMissingKeyWarning == nil && aiSettings.isConfigured ? PhoneStyle.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text("当前已选模型：\(aiSettings.activeModelBadgeText)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.06)))

            if connected {
                HStack(spacing: 10) {
                    CallLanguagePickerView()
                    Button {
                        calls.startAITranslate()
                    } label: {
                        Label("开启 AI 同传", systemImage: "waveform.and.mic")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PhoneStyle.green)

                    Button {
                        askingGoal = true
                    } label: {
                        Label("AI 替我说", systemImage: "sparkles")
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(!aiSettings.isConfigured)

                if let warn = aiSettings.activeMissingKeyWarning {
                    Text(warn)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if !aiSettings.isConfigured {
                    Text("在 设置 › AI 通话助手 填好 API Key 后可用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if ai.pendingTranslate {
                Label("接通后自动开启 AI 同声传译\(aiSettings.autoPickupGreeting ? " · 秒打招呼" : "")（客户语言：\(ai.language.name)）", systemImage: "waveform")
                    .font(.caption)
                    .foregroundStyle(PhoneStyle.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(PhoneStyle.green.opacity(0.12)))
            }
        }
        .sheet(isPresented: $askingGoal) { AIGoalSheet() }
    }
}

// MARK: - Full live split workspace (Left: bilingual chat log, Right: live rolling summary)

struct AICallWorkspaceView: View {
    @EnvironmentObject private var calls: CallCenter
    @EnvironmentObject private var ai: AICallAssistant
    @EnvironmentObject private var aiSettings: AICallSettings
    let connected: Bool
    @State private var askingGoal = false
    @State private var showPreviousDetails = false

    var body: some View {
        VStack(spacing: 10) {
            // Top live controls ribbon (Row 1: permanent active model badge + live state; Row 2: controls)
            controlBar

            if let error = ai.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            // Main two-column business call dashboard
            HStack(alignment: .top, spacing: 14) {
                chatColumn
                summaryColumn
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $askingGoal) { AIGoalSheet() }
    }

    // LEFT and RIGHT columns, and the chat column's parts, live in their own
    // properties: as one body the expression was too big for the CI compiler
    // to type-check in time.
    private var chatColumn: some View {
        // LEFT: Live symmetric bilingual chat log
        VStack(spacing: 0) {
            chatHeader
            Divider()
            chatLog
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chatBackground)
    }

    private var chatHeader: some View {
        let count: Int = ai.captions.filter { $0.speaker != .note }.count
        return HStack {
            Label("实时双语对话", systemImage: "bubble.left.and.bubble.right.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(count) 条")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var emptyChatHint: String {
        let model: String = ai.activeEngineBadge.isEmpty ? aiSettings.activeModelBadgeText : ai.activeEngineBadge
        return "AI 同传已就绪（当前模型：\(model)）：你直接说中文，客户那边马上听到地道\(ai.language.name)；客户开口后中文也会实时显示在这里。"
    }

    private var chatMessages: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if ai.captions.isEmpty {
                Text(emptyChatHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 20)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            ForEach(ai.captions) { c in
                CallChatBubble(
                    who: c.speaker.label,
                    text: c.text,
                    chinese: c.chinese,
                    translation: c.translation,
                    timestamp: c.timestamp,
                    live: c.live
                )
                .id(c.id)
            }
            Color.clear.frame(height: 1).id("chat-bottom")
        }
        .padding(12)
    }

    // Grows whenever a caption is added or the live one gets longer.
    private var chatScrollKey: Int {
        guard let last = ai.captions.last else { return 0 }
        let text: Int = last.text.count
        let chinese: Int = last.chinese?.count ?? 0
        let translation: Int = last.translation?.count ?? 0
        return ai.captions.count &* 1_000_003 &+ text &+ chinese &* 31 &+ translation &* 997
    }

    private var chatLog: some View {
        ScrollViewReader { proxy in
            ScrollView { chatMessages }
                .onChange(of: ai.captions.count) { _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: chatScrollKey) { _ in
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                }
        }
    }

    private var chatBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.primary.opacity(0.035))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.7)
            )
    }

    private var summaryColumn: some View {
        // RIGHT: Pinned customer turn-end digest + live rolling business summary + previous call brief
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if ai.mode == .translate && (aiSettings.autoCustomerTurnDigest || aiSettings.customerDigestVoiceMode || ai.latestCustomerDigest != nil) {
                    CustomerTurnDigestCard(
                        digest: ai.latestCustomerDigest,
                        isUpdating: ai.isDigestingCustomerTurn,
                        voiceMode: aiSettings.customerDigestVoiceMode,
                        onSummarizeNow: { ai.digestLatestCustomerTurnNow() }
                    )
                }

                StructuredSummaryCard(
                    summary: ai.liveSummary,
                    fallbackText: ai.summary,
                    title: "实时谈话概要",
                    isUpdating: ai.isSummarizing,
                    compact: true,
                    onRefresh: { ai.refreshLiveSummaryNow() },
                    onCopy: copyLiveSummary
                )

                if let err = ai.summaryError {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                if let prev = ai.previousCall {
                    previousCallCard(prev)
                }
            }
        }
        .frame(minWidth: 270, idealWidth: 310, maxWidth: 340, maxHeight: .infinity)
    }

    private var controlBar: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Row 1: Permanent active model indicator + live speaking phase (never hides the model name!)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ai.isOn ? PhoneStyle.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(ai.isOn
                         ? "运行中 · \(ai.activeEngineBadge.isEmpty ? aiSettings.activeModelShortName : ai.activeEngineBadge)"
                         : "已暂停 · \(aiSettings.activeModelShortName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ai.isOn ? PhoneStyle.green : .secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill((ai.isOn ? PhoneStyle.green : Color.secondary).opacity(0.14))
                )

                if !ai.phase.isEmpty {
                    let highlight = ai.directMicPassthrough || ai.holdingLongSentence
                    Label(ai.phase, systemImage: ai.directMicPassthrough ? "mic.fill" : (ai.holdingLongSentence ? "text.bubble.fill" : "waveform"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(highlight ? Color.orange : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(highlight ? Color.orange.opacity(0.15) : Color.primary.opacity(0.06))
                        )
                }

                Spacer()
            }

            // Row 2: Action buttons
            HStack(spacing: 8) {
                if ai.mode == .translate {
                    CallLanguagePickerView()

                    Button {
                        ai.setHeadsetMode(!aiSettings.headsetMode)
                    } label: {
                        Label(aiSettings.headsetMode ? "耳机全双工" : "外放防回声",
                              systemImage: aiSettings.headsetMode ? "headphones" : "speaker.wave.2")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(aiSettings.headsetMode ? PhoneStyle.green : .secondary)
                    .controlSize(.small)
                    .help(aiSettings.headsetMode
                          ? "已开耳机模式：边听中文边说话不闭麦"
                          : "外放防回声中；戴上耳机后点此切换为全双工")

                    Menu {
                        Button("原声静音 (0%)") { ai.setCallerMonitorVolume(0.0) }
                        Button("轻背景原声 (18% 推荐)") { ai.setCallerMonitorVolume(0.18) }
                        Button("较清晰原声 (40%)") { ai.setCallerMonitorVolume(0.40) }
                    } label: {
                        Label(monitorVolumeLabel, systemImage: "ear")
                            .font(.caption)
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .help("调节客户原声在你耳机里的背景音量")

                    Button {
                        ai.setDirectMicPassthrough(!ai.directMicPassthrough)
                    } label: {
                        Label(ai.directMicPassthrough ? "原声直说中" : "直说原声",
                              systemImage: ai.directMicPassthrough ? "mic.fill" : "mic.badge.plus")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(ai.directMicPassthrough ? .orange : .secondary)
                    .controlSize(.small)
                    .help("点开后直接把你的原声传给客户（例如直接说 Yes/OK 或报英文拼写），再点一次恢复同传")

                    // Doubao-style smart long-sentence button: ONLY shown when active engine supports it.
                    if ai.supportsLongSentenceHold {
                        LongSentenceHoldButton(
                            isHolding: ai.holdingLongSentence,
                            onSetHold: { ai.setLongSentenceHold($0) }
                        )
                    }

                    // Customer turn-end voice digest mode toggle
                    Button {
                        ai.setCustomerDigestVoiceMode(!aiSettings.customerDigestVoiceMode)
                    } label: {
                        Label(aiSettings.customerDigestVoiceMode ? "客户说完汇总念" : "客户实时翻",
                              systemImage: aiSettings.customerDigestVoiceMode ? "lightbulb.fill" : "ear.and.waveform")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .tint(aiSettings.customerDigestVoiceMode ? .orange : .secondary)
                    .controlSize(.small)
                    .help(aiSettings.customerDigestVoiceMode
                          ? "当前：客户说话时只出字幕，停嘴后直接念理顺后的中文核心意思；点此切回实时边听边翻"
                          : "当前：客户说话时实时翻中文，停嘴后弹出「核心意思」卡片；点此可改成等客户说完再整段念中文")

                    Button {
                        ai.clearOutboundQueue()
                    } label: {
                        Image(systemName: "forward.end")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("跳过尚未播完的外语队列，立刻跟上新话")
                } else if !ai.isOn && connected {
                    CallLanguagePickerView()
                    Button {
                        calls.startAITranslate()
                    } label: {
                        Label("重新开启 AI 同传", systemImage: "waveform.and.mic")
                            .font(.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PhoneStyle.green)
                    .controlSize(.small)
                    .disabled(!aiSettings.isConfigured)

                    Button {
                        askingGoal = true
                    } label: {
                        Label("AI 替我说", systemImage: "sparkles")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!aiSettings.isConfigured)
                }

                Spacer()
            }
        }
    }

    private var monitorVolumeLabel: String {
        if aiSettings.callerMonitorVolume <= 0.01 { return "原声静音" }
        if aiSettings.callerMonitorVolume >= 0.30 { return "原声40%" }
        return "原声18%"
    }

    private func copyLiveSummary() {
        let text = ai.liveSummary?.plainText ?? ai.summary ?? ""
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.shared.show("实时谈话概要已复制", .success)
    }

    private static let previousCallDateFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "M月d日 HH:mm"
        return df
    }()

    @ViewBuilder
    private func previousCallCard(_ record: AICallRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { showPreviousDetails.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("上次通话回顾 · \(Self.previousCallDateFmt.string(from: record.date))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: showPreviousDetails ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(record.topicPreview)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(showPreviousDetails ? nil : 2)

            if showPreviousDetails {
                if let s = record.structuredSummary {
                    if !s.agreed.isEmpty {
                        Text("上次已定：" + s.agreed.joined(separator: "；"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !s.nextSteps.isEmpty {
                        Text("上次待跟进：" + s.nextSteps.joined(separator: "；"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                } else if let text = record.summary, !text.isEmpty {
                    Text(text)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }
}

/// Compact one-line banner shown before AI starts when you have talked to this customer before.
private struct PreviousCallBanner: View {
    let record: AICallRecord

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("上次通话（\(Self.df.string(from: record.date))）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(record.topicPreview)
                    .font(.caption)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
    }
}

/// Reusable language selector shared between pre-call panel and live toolbar.
struct CallLanguagePickerView: View {
    @EnvironmentObject private var ai: AICallAssistant

    var body: some View {
        Picker("", selection: Binding(
            get: { ai.autoLanguage ? "auto" : ai.language.id },
            set: { value in
                if value == "auto" {
                    ai.autoLanguage = true
                } else {
                    ai.autoLanguage = false
                    ai.setTargetLanguage(CallLanguage.find(value))
                }
            }
        )) {
            ForEach(CallLanguage.all) { Text("客户说\($0.name)").tag($0.id) }
            Divider()
            Text(ai.autoLanguage ? "开头自动识别（\(ai.language.name)）" : "开头自动识别").tag("auto")
        }
        .labelsHidden()
        .frame(width: 155)
    }
}

// MARK: - Settings (Per-Model Modular Cards + Live Active Status Banner)

struct AICallSettingsCard: View {
    @EnvironmentObject private var aiSettings: AICallSettings
    @StateObject private var catalog = AIModelCatalog.shared
    @StateObject private var voiceRecorder = VoiceSampleRecorder()
    @State private var testResult: String?
    @State private var testing = false
    @State private var sonioxTestResult: String?
    @State private var testingSoniox = false
    @State private var fishActionBusy = false
    @State private var fishActionMessage: String?
    @State private var fishOfferFreeSwitch = false
    @State private var showingHistory = false
    @State private var showDeepgram = false
    @State private var showExtras = false
    @State private var showGemini = false

    private let voices = ["cedar", "marin", "ash", "coral", "sage", "verse", "alloy", "ballad", "echo", "shimmer"]
    private let geminiVoices = ["Kore", "Aoede", "Leda", "Zephyr", "Puck", "Charon", "Fenrir", "Orus"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. TOP ACTIVE PIPELINE STATUS BANNER
            activeStatusBanner

            // 2. DEDICATED MODEL CARDS (one clear card per service/model!)
            openAICard
            sonioxCard
            fishVoiceCloneCard
            deepgramCard
            geminiCard
            extraVoiceAndMTCard

            // 3. CALL EXPERIENCE & ACCENT SETTINGS
            callExperienceCard
        }
        .padding(14)
        .sheet(isPresented: $showingHistory) { AICallHistorySheet() }
        .onAppear {
            if aiSettings.isUsingDeepgram || aiSettings.hasDeepgramKey { showDeepgram = true }
            if aiSettings.usesGemini || aiSettings.hasGeminiKey { showGemini = true }
            if aiSettings.effectiveCascadeTTS != "openai" || !aiSettings.cascadeMTBaseURL.isEmpty { showExtras = true }
        }
        .onDisappear {
            voiceRecorder.cancelRecording()
            voiceRecorder.stopPreview()
        }
    }

    // MARK: Top Active Banner

    private var activeStatusBanner: some View {
        let ready = aiSettings.isConfigured && aiSettings.activeMissingKeyWarning == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(ready ? PhoneStyle.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text("当前正在使用")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ready ? PhoneStyle.green : Color.orange)
                Text(aiSettings.activeModelBadgeText)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Button(testing ? "检测中…" : "检测当前组合") {
                    testing = true
                    testResult = nil
                    Task {
                        testResult = await AICallAssistant.testConnection()
                        testing = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(PhoneStyle.green)
                .controlSize(.small)
                .disabled(testing)

                Button("谈话记录…") { showingHistory = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if let warn = aiSettings.activeMissingKeyWarning {
                Label(warn, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let testResult {
                let isOK = testResult.contains("正常") || testResult.contains("就绪") || testResult.contains("可用")
                Label(testResult, systemImage: isOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(isOK ? PhoneStyle.green : Color.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill((ready ? PhoneStyle.green : Color.orange).opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder((ready ? PhoneStyle.green : Color.orange).opacity(0.35), lineWidth: 1.2)
                )
        )
    }

    // MARK: Card 1 — OpenAI (ChatGPT)

    private var openAICard: some View {
        let primaryActive = aiSettings.isUsingOpenAIDirectRealtime || aiSettings.isUsingOpenAISimultaneous || aiSettings.isUsingOpenAICascadeOnly
        let assisting = aiSettings.isUsingSoniox || aiSettings.isUsingDeepgram
        return modelCard(
            title: "OpenAI（ChatGPT）",
            subtitle: "核心引擎 · 负责整理意译、真人声播报与谈话概要",
            icon: "sparkles",
            highlighted: primaryActive,
            accentColor: PhoneStyle.green,
            keyConfigured: aiSettings.hasOpenAIKey,
            headerTrailing: {
                HStack(spacing: 6) {
                    if primaryActive {
                        let role = aiSettings.isUsingOpenAISimultaneous ? "正在使用 · 边说边翻" : "正在使用 · 真人声"
                        statusPill(role, color: PhoneStyle.green)
                    } else if assisting {
                        statusPill("协同中 · 意译+真人声", color: .blue)
                        Button("切回纯 OpenAI") {
                            aiSettings.activateOpenAIRealtime()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("启用 OpenAI") {
                            aiSettings.activateOpenAIRealtime()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PhoneStyle.green)
                        .controlSize(.small)
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                row("API Key") {
                    SecureField("sk-…", text: $aiSettings.apiKey)
                        .textFieldStyle(.roundedBorder)
                }
                row("服务地址") {
                    TextField("https://api.openai.com", text: $aiSettings.baseURL)
                        .textFieldStyle(.roundedBorder)
                }
                row("AI 的声音") {
                    Picker("", selection: $aiSettings.voice) {
                        ForEach(voices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    Text("推荐 cedar（男声）或 marin（女声）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                if primaryActive {
                    row("纯 OpenAI 模式") {
                        HStack(spacing: 6) {
                            modeButton("旗舰真人声 WebRTC", active: aiSettings.isUsingOpenAIDirectRealtime) {
                                aiSettings.activateOpenAIRealtime()
                            }
                            modeButton("边说边翻同传", active: aiSettings.isUsingOpenAISimultaneous) {
                                aiSettings.activateOpenAISimultaneous()
                            }
                        }
                        Spacer()
                    }
                    Toggle("使用 WebRTC UDP 通道（更快更稳，连不上自动回退 WebSocket）", isOn: $aiSettings.useWebRTC)
                        .font(.caption)
                        .padding(.leading, 102)
                }

                Divider().padding(.vertical, 2)

                HStack(spacing: 8) {
                    Text("模型选择")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await catalog.fetchOpenAI(base: aiSettings.trimmedBase, key: aiSettings.apiKey) }
                    } label: {
                        Label(catalog.openAILoading ? "获取中…" : "获取模型", systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(catalog.openAILoading || !aiSettings.hasOpenAIKey)
                    if let status = catalog.openAIStatus {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                            .lineLimit(1)
                    } else if !catalog.openAIAllModels.isEmpty {
                        Text("已缓存 \(catalog.openAIAllModels.count) 个模型，可随时点下拉切换")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                row("实时语音模型") {
                    ModelPickerField(
                        selection: $aiSettings.realtimeModel,
                        placeholder: "gpt-realtime-2.1",
                        recommended: catalog.openAIRealtimeModels,
                        all: catalog.openAIAllModels,
                        presets: ["gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime-1.5", "gpt-realtime-mini", "gpt-live-1.1"],
                        recommendedTitle: "实时语音模型",
                        onFetch: { Task { await catalog.fetchOpenAI(base: aiSettings.trimmedBase, key: aiSettings.apiKey) } }
                    )
                }
                row("整理意译模型") {
                    ModelPickerField(
                        selection: $aiSettings.cascadeMTModel,
                        placeholder: "gpt-5.4-nano",
                        recommended: catalog.openAITextModels,
                        all: catalog.openAIAllModels,
                        presets: ["gpt-5.4-nano", "gpt-5.4-mini", "gpt-5-nano", "gpt-4.1-mini", "gpt-4o-mini"],
                        recommendedTitle: "推荐文字模型",
                        onFetch: { Task { await catalog.fetchOpenAI(base: aiSettings.trimmedBase, key: aiSettings.apiKey) } }
                    )
                }
                row("谈话概要模型") {
                    ModelPickerField(
                        selection: $aiSettings.textModel,
                        placeholder: "gpt-5.4-mini",
                        recommended: catalog.openAITextModels,
                        all: catalog.openAIAllModels,
                        presets: ["gpt-5.4-mini", "gpt-5.4-nano", "gpt-5-mini", "gpt-4.1-mini", "gpt-4o-mini"],
                        recommendedTitle: "推荐文字模型",
                        onFetch: { Task { await catalog.fetchOpenAI(base: aiSettings.trimmedBase, key: aiSettings.apiKey) } }
                    )
                }
            }
        }
    }

    // MARK: Card 2 — Soniox (Always visible dedicated card!)

    private var sonioxCard: some View {
        let active = aiSettings.isUsingSoniox
        return modelCard(
            title: "Soniox 语音识别",
            subtitle: "专克中文地方口音、英文各国口音/俚语和电话音质（推荐搭配 OpenAI）",
            icon: "ear.and.waveform",
            highlighted: active,
            accentColor: PhoneStyle.green,
            keyConfigured: aiSettings.hasSonioxKey,
            headerTrailing: {
                HStack(spacing: 6) {
                    if active {
                        statusPill("正在使用中", color: PhoneStyle.green)
                        Button("停用") {
                            aiSettings.activateOpenAIRealtime()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("启用 Soniox") {
                            aiSettings.activateSoniox()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PhoneStyle.green)
                        .controlSize(.small)
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                row("Soniox Key") {
                    SecureField("在这里粘贴你的 Soniox API Key", text: $aiSettings.sonioxKey)
                        .textFieldStyle(.roundedBorder)
                }
                row("识别模型") {
                    ModelPickerField(
                        selection: $aiSettings.sonioxModel,
                        placeholder: "stt-rt-v6",
                        recommended: catalog.sonioxRealtimeModels,
                        all: catalog.sonioxAllModels,
                        presets: ["stt-rt-v6", "stt-rt-v5", "stt-rt-v4", "stt-rt-v3"],
                        recommendedTitle: "实时流式模型（通话推荐）",
                        onFetch: { Task { await catalog.fetchSoniox(key: aiSettings.sonioxKey) } }
                    )
                    Button {
                        Task { await catalog.fetchSoniox(key: aiSettings.sonioxKey) }
                    } label: {
                        Label(catalog.sonioxLoading ? "获取中…" : "获取模型", systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(catalog.sonioxLoading || !aiSettings.hasSonioxKey)

                    Button(testingSoniox ? "测试中…" : "测试连通") {
                        testingSoniox = true
                        sonioxTestResult = nil
                        Task {
                            let res = await FastCascadeSession.testSonioxConnection(
                                key: aiSettings.sonioxKey,
                                model: aiSettings.sonioxModel
                            )
                            switch res {
                            case .ok(let ms):
                                let m = aiSettings.sonioxModel.isEmpty ? "stt-rt-v6" : aiSettings.sonioxModel
                                sonioxTestResult = "✓ Soniox \(m) 连通正常（\(ms) ms）"
                            case .fail(let msg):
                                sonioxTestResult = "✕ \(msg)"
                            }
                            testingSoniox = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(testingSoniox || !aiSettings.hasSonioxKey)
                }
                if let status = catalog.sonioxStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                        .padding(.leading, 102)
                }
                if let sonioxTestResult {
                    Text(sonioxTestResult)
                        .font(.caption)
                        .foregroundStyle(sonioxTestResult.hasPrefix("✓") ? PhoneStyle.green : .orange)
                        .padding(.leading, 102)
                }
                Text("点击右上角「启用 Soniox」后，通话时你和客户的声音都先由 Soniox 听写（支持双向回声抵消和「说长句」），再交由 OpenAI 理顺意思并用真人声播出。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 102)
            }
        }
    }

    // MARK: Card 3 — Fish Audio My Cloned Voice (Pay-As-You-Go Cross-Lingual Voice Cloning!)

    private var fishVoiceCloneCard: some View {
        let enabled = aiSettings.fishVoiceCloneEnabled
        let ready = aiSettings.isFishVoiceCloneReady
        return modelCard(
            title: "Fish Audio 我的声音克隆",
            subtitle: "按量付费性价比最高 · 录 10 秒中文，让客户听到“你本人”在说流利英语",
            icon: "person.wave.2.fill",
            highlighted: enabled,
            accentColor: ready ? PhoneStyle.green : .orange,
            keyConfigured: aiSettings.hasFishKey,
            headerTrailing: {
                HStack(spacing: 6) {
                    if enabled {
                        statusPill(ready ? "外语正用我的声音" : "已开 · 待补 Key/音色", color: ready ? PhoneStyle.green : .orange)
                        Button("停用") {
                            aiSettings.setFishVoiceCloneEnabled(false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("启用我的音色") {
                            aiSettings.setFishVoiceCloneEnabled(true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PhoneStyle.green)
                        .controlSize(.small)
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                row("Fish Key") {
                    SecureField("粘贴你的 Fish Audio API Key（按量充值、不用开月卡）", text: $aiSettings.fishKey)
                        .textFieldStyle(.roundedBorder)
                }
                row("合成模型") {
                    ModelPickerField(
                        selection: $aiSettings.fishModel,
                        placeholder: "s2.1-pro",
                        recommended: ["s2.1-pro", "s2.1-pro-free", "s2-pro", "s1"],
                        all: ["s2.1-pro", "s2.1-pro-free", "s2-pro", "s1"],
                        presets: ["s2.1-pro", "s2.1-pro-free", "s2-pro", "s1"],
                        recommendedTitle: "Fish Audio 实时模型（s2.1-pro 生产推荐 / s2.1-pro-free 免费试）",
                        onFetch: { Task { await catalog.fetchFishVoices(key: aiSettings.fishKey) } }
                    )
                }
                row("我的音色 ID") {
                    TextField("录音克隆自动填入，或点右侧获取账号里的音色", text: $aiSettings.fishVoiceID)
                        .textFieldStyle(.roundedBorder)

                    Menu {
                        if catalog.fishVoices.isEmpty {
                            Text("还没有拉取音色（点右侧「获取音色」或直接下方录音克隆）")
                        } else {
                            Section("你 Fish Audio 账号里的音色") {
                                ForEach(catalog.fishVoices) { item in
                                    Button {
                                        aiSettings.fishVoiceID = item.id
                                        aiSettings.fishVoiceTitle = item.title
                                    } label: {
                                        let label = "\(item.title)（\(item.id.prefix(8))…）"
                                        if aiSettings.fishVoiceID == item.id {
                                            Label(label, systemImage: "checkmark")
                                        } else {
                                            Text(label)
                                        }
                                    }
                                }
                            }
                        }
                        Divider()
                        Button {
                            Task { await catalog.fetchFishVoices(key: aiSettings.fishKey) }
                        } label: {
                            Label("刷新账号音色列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Text(catalog.fishVoices.isEmpty ? "选音色" : "选音色 (\(catalog.fishVoices.count))")
                            .font(.caption)
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()

                    Button {
                        Task { await catalog.fetchFishVoices(key: aiSettings.fishKey) }
                    } label: {
                        Label(catalog.fishLoading ? "获取中…" : "获取音色", systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(catalog.fishLoading || !aiSettings.hasFishKey)
                }

                if let status = catalog.fishStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                        .padding(.leading, 102)
                }

                row("外语语速") {
                    Picker("", selection: $aiSettings.fishSpeechSpeed) {
                        Text("0.85x 偏慢超清楚").tag(0.85)
                        Text("0.95x 清晰电话推荐").tag(0.95)
                        Text("1.00x 标准语速").tag(1.0)
                        Text("1.10x 稍快").tag(1.1)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    Toggle("去空房间混响 · 电话清晰人声优化", isOn: $aiSettings.fishTelephoneClarity)
                        .font(.caption)
                    Spacer()
                }

                // One-click 10-15s in-app voice clone recorder + English voice preview!
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        if voiceRecorder.isRecording {
                            Button {
                                stopAndUploadVoiceClone()
                            } label: {
                                Label(String(format: "停止并克隆 (%.1fs)", voiceRecorder.elapsedSeconds),
                                      systemImage: "stop.circle.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .controlSize(.small)

                            Button("取消") {
                                voiceRecorder.cancelRecording()
                                fishActionMessage = nil
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            // Live mic level indicator bar
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.1))
                                    Capsule()
                                        .fill(PhoneStyle.green)
                                        .frame(width: max(4, geo.size.width * voiceRecorder.inputLevel))
                                        .animation(.linear(duration: 0.08), value: voiceRecorder.inputLevel)
                                }
                            }
                            .frame(width: 80, height: 7)
                        } else {
                            Button {
                                startVoiceSampleRecording()
                            } label: {
                                Label("录 10–15 秒克隆我的声音", systemImage: "mic.circle.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.accentColor)
                            .controlSize(.small)
                            .disabled(fishActionBusy || !aiSettings.hasFishKey)

                            Button {
                                importAudioFileForClone()
                            } label: {
                                Label("导入音频克隆…", systemImage: "folder")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(fishActionBusy || !aiSettings.hasFishKey)

                            Button {
                                previewClonedVoiceInEnglish()
                            } label: {
                                Label(voiceRecorder.isPlayingPreview ? "正在播放…" : "试听我说英文",
                                      systemImage: voiceRecorder.isPlayingPreview ? "speaker.wave.3.fill" : "play.circle")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(fishActionBusy || !aiSettings.hasFishKey || !aiSettings.hasFishVoiceID)
                        }
                        Spacer()
                    }

                    if voiceRecorder.isRecording {
                        let isoTag = voiceRecorder.usedVoiceIsolation ? "已开启苹果去回声降噪 · " : ""
                        Text("\(isoTag)请尽量贴近麦克风（10–20 厘米）自然念 15 秒：“你好，我是今天负责这批货对接的，价格、数量和发货时间咱们在电话里直接确认就行，有任何问题随时跟我说。”")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if let msg = fishActionMessage {
                        HStack(spacing: 8) {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(msg.hasPrefix("✓") ? PhoneStyle.green : (msg.hasPrefix("✕") ? .orange : .secondary))
                            if fishOfferFreeSwitch && aiSettings.fishModel != FishAudioService.freeFallbackModel {
                                Button("改用免费版 s2.1-pro-free") {
                                    aiSettings.fishModel = FishAudioService.freeFallbackModel
                                    fishOfferFreeSwitch = false
                                    fishActionMessage = "✓ 已切换到免费版 s2.1-pro-free，后续通话直接用你的克隆音色发声！"
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(PhoneStyle.green)
                                .controlSize(.mini)
                            }
                        }
                    } else {
                        Text("已内置去房间回声录音 + Fish 服务端音质清洗（enhance_audio_quality）+ 电话清晰均衡。如果之前录的样本有空房间感，建议戴耳机或贴近麦克风重新录 15 秒覆盖克隆。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                .padding(.leading, 102)
            }
        }
    }

    private func startVoiceSampleRecording() {
        fishActionMessage = nil
        do {
            try voiceRecorder.startRecording()
        } catch {
            fishActionMessage = "✕ 无法启动录音：\(error.localizedDescription)"
        }
    }

    private func stopAndUploadVoiceClone() {
        let secs = voiceRecorder.elapsedSeconds
        let wavData = voiceRecorder.stopAndExportWAV()
        guard secs >= 3.0, wavData.count > 10_000 else {
            fishActionMessage = "✕ 录音太短（不到 3 秒），请自然念 10–15 秒中文再停止"
            return
        }
        uploadVoiceClone(audioData: wavData, filename: "my-voice.wav", mimeType: "audio/wav")
    }

    private func importAudioFileForClone() {
        let panel = NSOpenPanel()
        panel.title = "选择 10–30 秒你的清晰人声录音（WAV / MP3 / M4A）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.wav, .mp3, .mpeg4Audio, .audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            fishActionMessage = "✕ 无法读取该音频文件"
            return
        }
        let ext = url.pathExtension.lowercased()
        let mime = ext == "mp3" ? "audio/mpeg" : (ext == "m4a" ? "audio/mp4" : "audio/wav")
        uploadVoiceClone(audioData: data, filename: url.lastPathComponent, mimeType: mime)
    }

    private func uploadVoiceClone(audioData: Data, filename: String, mimeType: String) {
        fishActionBusy = true
        fishActionMessage = "正在上传样本到 Fish Audio 克隆你的专属音色…"
        let key = aiSettings.fishKey
        let owner = aiSettings.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = owner.isEmpty ? "我的声音 (DJOneHub)" : "\(owner) 的声音"
        Task {
            defer { fishActionBusy = false }
            do {
                let item = try await FishAudioService.cloneVoice(
                    key: key,
                    title: title,
                    audioData: audioData,
                    filename: filename,
                    mimeType: mimeType
                )
                aiSettings.fishVoiceID = item.id
                aiSettings.fishVoiceTitle = item.title
                catalog.rememberFishVoice(item)
                fishActionMessage = "✓ 克隆成功！音色「\(item.title)」已保存（ID: \(item.id.prefix(10))…），点「试听我说英文」听听效果吧！"
            } catch {
                fishActionMessage = "✕ \(error.localizedDescription)"
            }
        }
    }

    private func previewClonedVoiceInEnglish() {
        fishActionBusy = true
        fishOfferFreeSwitch = false
        fishActionMessage = "正在用你的声音合成一句地道英文试听…"
        let key = aiSettings.fishKey
        let model = aiSettings.fishModel
        let voiceID = aiSettings.fishVoiceID
        let speed = aiSettings.fishSpeechSpeed
        let clarityEQ = aiSettings.fishTelephoneClarity
        let owner = aiSettings.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sample = owner.isEmpty
            ? "Hi there! Thanks for taking my call. Let's quickly confirm the shipment schedule and pricing together."
            : "Hi there, this is \(owner)! Thanks for taking my call. Let's quickly confirm the shipment schedule and pricing together."
        Task {
            defer { fishActionBusy = false }
            do {
                let res = try await FishAudioService.synthesizePCM24kWithFallback(
                    key: key,
                    model: model,
                    voiceID: voiceID,
                    text: sample,
                    speed: speed
                )
                let playbackPCM = clarityEQ ? TelephoneVoiceClarityFilter().process(res.pcm24k) : res.pcm24k
                try voiceRecorder.playPreviewPCM24k(playbackPCM)
                if res.fellBackToFree {
                    fishOfferFreeSwitch = true
                    fishActionMessage = "✓ 已用免费版 \(res.effectiveModel) 播放你的声音试听（\(model) 余额不足，点右侧直接切免费版，或去 fish.audio 充值）"
                } else {
                    fishActionMessage = "✓ 正在播放你本人音色的英文试听（\(res.effectiveModel)）"
                }
            } catch {
                fishActionMessage = "✕ \(error.localizedDescription)"
            }
        }
    }

    // MARK: Card 4 — Deepgram

    private var deepgramCard: some View {
        let active = aiSettings.isUsingDeepgram
        return modelCard(
            title: "Deepgram 语音识别",
            subtitle: "备选极速语音识别（支持 Nova-3 等流式模型）",
            icon: "waveform",
            highlighted: active,
            accentColor: PhoneStyle.green,
            keyConfigured: aiSettings.hasDeepgramKey,
            headerTrailing: {
                HStack(spacing: 6) {
                    if active {
                        statusPill("正在使用中", color: PhoneStyle.green)
                        Button("停用") { aiSettings.activateOpenAIRealtime() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } else {
                        Button(showDeepgram ? "收起" : "配置") {
                            withAnimation(.easeInOut(duration: 0.15)) { showDeepgram.toggle() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("启用 Deepgram") {
                            showDeepgram = true
                            aiSettings.activateDeepgram()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        ) {
            if showDeepgram || active {
                VStack(alignment: .leading, spacing: 8) {
                    row("Deepgram Key") {
                        SecureField("粘贴 Deepgram API Key", text: $aiSettings.deepgramKey)
                            .textFieldStyle(.roundedBorder)
                    }
                    row("识别模型") {
                        ModelPickerField(
                            selection: $aiSettings.deepgramModel,
                            placeholder: "nova-3",
                            recommended: catalog.deepgramModels,
                            all: catalog.deepgramModels,
                            presets: ["nova-3", "nova-3-general", "nova-2", "nova-2-phonecall"],
                            recommendedTitle: "流式识别模型",
                            onFetch: { Task { await catalog.fetchDeepgram(key: aiSettings.deepgramKey) } }
                        )
                        Button {
                            Task { await catalog.fetchDeepgram(key: aiSettings.deepgramKey) }
                        } label: {
                            Label(catalog.deepgramLoading ? "获取中…" : "获取模型", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(catalog.deepgramLoading || !aiSettings.hasDeepgramKey)
                    }
                    if let status = catalog.deepgramStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                            .padding(.leading, 102)
                    }
                }
            }
        }
    }

    // MARK: Card 4 — Gemini Live

    private var geminiCard: some View {
        let active = aiSettings.usesGemini
        return modelCard(
            title: "Gemini Live",
            subtitle: "Google 实时双向语音模型（独立替代 OpenAI）",
            icon: "sparkle",
            highlighted: active,
            accentColor: PhoneStyle.green,
            keyConfigured: aiSettings.hasGeminiKey,
            headerTrailing: {
                HStack(spacing: 6) {
                    if active {
                        statusPill("正在使用中", color: PhoneStyle.green)
                    } else {
                        Button(showGemini ? "收起" : "配置") {
                            withAnimation(.easeInOut(duration: 0.15)) { showGemini.toggle() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("启用 Gemini") {
                            showGemini = true
                            aiSettings.activateGemini()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        ) {
            if showGemini || active {
                VStack(alignment: .leading, spacing: 8) {
                    row("Gemini Key") {
                        SecureField("AIza…", text: $aiSettings.geminiKey)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            Task { await catalog.fetchGemini(key: aiSettings.geminiKey) }
                        } label: {
                            Label(catalog.geminiLoading ? "获取中…" : "获取模型", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(catalog.geminiLoading || !aiSettings.hasGeminiKey)
                    }
                    if let status = catalog.geminiStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                            .padding(.leading, 102)
                    }
                    row("实时语音模型") {
                        ModelPickerField(
                            selection: $aiSettings.geminiModel,
                            placeholder: "gemini-3.8-live",
                            recommended: catalog.geminiLiveModels,
                            all: catalog.geminiAllModels,
                            presets: ["gemini-3.8-live", "gemini-2.5-flash-native-audio-preview", "gemini-2.0-flash-live-001"],
                            recommendedTitle: "支持实时语音的模型",
                            onFetch: { Task { await catalog.fetchGemini(key: aiSettings.geminiKey) } }
                        )
                    }
                    row("概要文字模型") {
                        ModelPickerField(
                            selection: $aiSettings.geminiTextModel,
                            placeholder: "gemini-flash-latest",
                            recommended: catalog.geminiTextModels,
                            all: catalog.geminiAllModels,
                            presets: ["gemini-flash-latest", "gemini-2.5-flash", "gemini-2.5-pro"],
                            recommendedTitle: "文字总结模型",
                            onFetch: { Task { await catalog.fetchGemini(key: aiSettings.geminiKey) } }
                        )
                    }
                    row("AI 的声音") {
                        Picker("", selection: $aiSettings.geminiVoice) {
                            ForEach(geminiVoices, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: Card 5 — Optional Extra Voice / Fast MT (Cartesia / ElevenLabs / Groq)

    private var extraVoiceAndMTCard: some View {
        let customTTS = aiSettings.effectiveCascadeTTS != "openai"
        let customMT = !aiSettings.cascadeMTBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
        let ttsBadge: String = {
            switch aiSettings.effectiveCascadeTTS {
            case "cartesia": return "人声：Cartesia"
            case "elevenlabs": return "人声：ElevenLabs"
            default: return "人声：OpenAI 默认"
            }
        }()
        return modelCard(
            title: "扩展人声与第三方意译（可选）",
            subtitle: "搭配 Soniox / Deepgram 接力时，可换 Cartesia / ElevenLabs 人声或 Groq / OpenRouter 等意译接口",
            icon: "slider.horizontal.3",
            highlighted: customTTS || customMT,
            accentColor: .blue,
            keyConfigured: customTTS || customMT,
            hideUnconfiguredTag: true,
            headerTrailing: {
                HStack(spacing: 6) {
                    statusPill(ttsBadge, color: customTTS ? .blue : .secondary)
                    Button(showExtras ? "收起" : "展开设置") {
                        withAnimation(.easeInOut(duration: 0.15)) { showExtras.toggle() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        ) {
            if showExtras {
                VStack(alignment: .leading, spacing: 8) {
                    row("人声引擎") {
                        Picker("", selection: $aiSettings.cascadeTTSProvider) {
                            Text("OpenAI 真人声（免额外 Key）").tag("openai")
                            Text("Cartesia Sonic（~80ms 极速）").tag("cartesia")
                            Text("ElevenLabs Flash（超拟真）").tag("elevenlabs")
                        }
                        .labelsHidden()
                        .frame(width: 240)
                        Spacer()
                    }
                    if aiSettings.cascadeTTSProvider == "cartesia" {
                        row("Cartesia Key") {
                            SecureField("Cartesia API Key", text: $aiSettings.cartesiaKey)
                                .textFieldStyle(.roundedBorder)
                        }
                        row("Voice ID") {
                            TextField("可选：留空使用默认自然人声", text: $aiSettings.cartesiaVoiceID)
                                .textFieldStyle(.roundedBorder)
                        }
                    } else if aiSettings.cascadeTTSProvider == "elevenlabs" {
                        row("Eleven Key") {
                            SecureField("ElevenLabs API Key", text: $aiSettings.elevenLabsKey)
                                .textFieldStyle(.roundedBorder)
                        }
                        row("Voice ID") {
                            TextField("可选：留空使用默认自然人声", text: $aiSettings.elevenLabsVoiceID)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    Divider().padding(.vertical, 2)
                    row("第三方意译地址") {
                        TextField("可选：Groq / Cerebras / OpenRouter 等兼容地址（留空则用 OpenAI）", text: $aiSettings.cascadeMTBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    if !aiSettings.cascadeMTBaseURL.trimmingCharacters(in: .whitespaces).isEmpty {
                        row("第三方意译 Key") {
                            SecureField("第三方意译 API Key", text: $aiSettings.cascadeMTKey)
                                .textFieldStyle(.roundedBorder)
                        }
                        row("第三方意译模型") {
                            ModelPickerField(
                                selection: $aiSettings.cascadeMTModel,
                                placeholder: "llama-3.3-70b-versatile",
                                recommended: catalog.customMTModels,
                                all: catalog.customMTModels,
                                presets: ["llama-3.3-70b-versatile", "qwen-qwq-32b", "gpt-5.4-nano"],
                                recommendedTitle: "已获取的第三方模型",
                                onFetch: {
                                    Task {
                                        await catalog.fetchCustomMT(
                                            base: aiSettings.cascadeMTBaseURL,
                                            key: aiSettings.cascadeMTKey,
                                            fallbackBase: aiSettings.trimmedBase,
                                            fallbackKey: aiSettings.apiKey
                                        )
                                    }
                                }
                            )
                            Button {
                                Task {
                                    await catalog.fetchCustomMT(
                                        base: aiSettings.cascadeMTBaseURL,
                                        key: aiSettings.cascadeMTKey,
                                        fallbackBase: aiSettings.trimmedBase,
                                        fallbackKey: aiSettings.apiKey
                                    )
                                }
                            } label: {
                                Label(catalog.customMTLoading ? "获取中…" : "获取模型", systemImage: "arrow.clockwise")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(catalog.customMTLoading)
                        }
                        if let status = catalog.customMTStatus {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(status.hasPrefix("✓") ? PhoneStyle.green : .orange)
                                .padding(.leading, 102)
                        }
                    }
                }
            }
        }
    }

    // MARK: Card 6 — General Call & Accent Controls

    private var callExperienceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("通话体验与口音优化（对所有模型生效）", systemImage: "phone.badge.waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Toggle("我戴着耳机（全双工：边听中文边说话不闭麦，开启近场降噪）", isOn: $aiSettings.headsetMode)
                .font(.callout)

            row("客户原声音量") {
                Picker("", selection: $aiSettings.callerMonitorVolume) {
                    Text("静音 (0%)").tag(0.0)
                    Text("轻背景 (18% · 推荐)").tag(0.18)
                    Text("较清晰 (40%)").tag(0.40)
                }
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }

            row("口音识别节奏") {
                Picker("", selection: $aiSettings.vadPace) {
                    Text("极速抢答 (280ms)").tag("fast")
                    Text("均衡推荐 (400ms · 口音更准)").tag("balanced")
                    Text("稳准长句 (560ms · 重口音更稳)").tag("accurate")
                }
                .labelsHidden()
                .frame(width: 230)
                Spacer()
            }

            row("常用词/口音") {
                TextField("可选：填常聊的词、产品名、客户名或口音，如：发货、报价、Roy、南方口音", text: $aiSettings.glossary)
                    .textFieldStyle(.roundedBorder)
            }
            Text("填在这里的行业词、人名和口音提示，会自动喂给 Soniox / OpenAI 听写与翻译。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.leading, 102)

            Divider().padding(.vertical, 2)

            Toggle("接通瞬间自动向客户打一声招呼（响铃时提前用你的音色合成，接通 0 延迟播出，消除冷场）", isOn: $aiSettings.autoPickupGreeting)
                .font(.callout)
            if aiSettings.autoPickupGreeting {
                row("接通开场白") {
                    TextField("留空自动按语种说 Hello! / もしもし!，也可自定义如 Hi, this is Wei!", text: $aiSettings.pickupGreetingText)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Toggle("通话中自动滚动更新「实时谈话概要」（防忘掉前面聊的内容）", isOn: $aiSettings.autoLiveSummary)
                .font(.callout)

            Toggle("客户说完一整段自动弹出「核心意思」卡片（轮到你接话时一眼看懂）", isOn: $aiSettings.autoCustomerTurnDigest)
                .font(.callout)

            Toggle("客户说完再整段念中文给我（客户讲时先出字幕，停嘴后播理顺后的汇总）", isOn: $aiSettings.customerDigestVoiceMode)
                .font(.callout)

            Toggle("新号码开头自动识别客户语言（识别一次即锁定，不中途乱跳）", isOn: $aiSettings.autoDetectLanguage)
                .font(.callout)

            row("你的称呼") {
                TextField("AI 替你说话时怎么称呼你，例如 Wei", text: $aiSettings.ownerName)
                    .textFieldStyle(.roundedBorder)
            }
            Toggle("来电响几声后让 AI 自动接听，问清对方是谁、什么事", isOn: $aiSettings.autoScreenIncoming)

            Text("强烈建议商务同传时戴耳机并勾选「我戴着耳机」，客户原声不会回传，你可以随时自然插话。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.03))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                )
        )
    }

    // MARK: Reusable Card & Pill Building Blocks

    @ViewBuilder
    private func modelCard<Trailing: View, Content: View>(
        title: String,
        subtitle: String,
        icon: String,
        highlighted: Bool,
        accentColor: Color,
        keyConfigured: Bool,
        hideUnconfiguredTag: Bool = false,
        @ViewBuilder headerTrailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(highlighted ? accentColor : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                        if keyConfigured {
                            Text("已填 Key")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(PhoneStyle.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(PhoneStyle.green.opacity(0.14)))
                        } else if !hideUnconfiguredTag {
                            Text("未填 Key")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                headerTrailing()
            }

            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(highlighted ? accentColor.opacity(0.065) : Color.primary.opacity(0.03))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(highlighted ? accentColor.opacity(0.55) : Color.primary.opacity(0.09),
                                      lineWidth: highlighted ? 1.4 : 0.8)
                )
        )
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private func modeButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                }
                Text(title).font(.caption)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(active ? PhoneStyle.green.opacity(0.18) : Color.primary.opacity(0.06))
            )
            .foregroundStyle(active ? PhoneStyle.green : .primary)
        }
        .buttonStyle(.plain)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)
            content()
        }
    }
}

/// Smart Doubao-style button:
/// - Press & hold (> 0.35s) while speaking a long rambling thought, then release to organize & translate.
/// - Quick click (< 0.35s) locks hands-free long-sentence mode; click again when done to organize & translate.
private struct LongSentenceHoldButton: View {
    let isHolding: Bool
    let onSetHold: (Bool) -> Void

    @State private var pressStartedAt: Date?
    @State private var startedOnThisPress = false

    var body: some View {
        let isActivelyPressed = pressStartedAt != nil
        let labelText: String = {
            if isHolding {
                return (isActivelyPressed && startedOnThisPress) ? "松手·理顺并翻" : "说完·理顺并翻"
            }
            return "按住/点说长句"
        }()
        HStack(spacing: 4) {
            Image(systemName: isHolding ? "paperplane.fill" : "text.bubble")
                .font(.caption)
            Text(labelText)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHolding ? Color.orange : Color.accentColor.opacity(0.88))
        )
        .scaleEffect(isActivelyPressed ? 0.97 : 1.0)
        .animation(.easeOut(duration: 0.1), value: isActivelyPressed)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard pressStartedAt == nil else { return }
                    pressStartedAt = Date()
                    if !isHolding {
                        startedOnThisPress = true
                        onSetHold(true)
                    } else {
                        startedOnThisPress = false
                    }
                }
                .onEnded { _ in
                    let duration = pressStartedAt.map { Date().timeIntervalSince($0) } ?? 0
                    pressStartedAt = nil
                    if startedOnThisPress {
                        // Held down while talking (> 0.35s): release immediately finalizes & translates!
                        // Quick click (< 0.35s): stay locked in hands-free long-sentence mode until next click.
                        if duration >= 0.35 {
                            onSetHold(false)
                        }
                    } else {
                        // Was already locked in long-sentence mode: this click finishes & translates!
                        onSetHold(false)
                    }
                    startedOnThisPress = false
                }
        )
        .help(isHolding
              ? "长句收音中：放心慢慢说完、停顿也不打断；松手或再点一下立即理顺意思并翻给客户"
              : "像豆包输入法一样：按住说话松手即理顺翻译，或轻点一下双手解放说完再点发送")
    }
}

/// Editable model text field paired with a live-fetched dropdown menu so users
/// can either pick from real API models or type any custom model ID freely.
private struct ModelPickerField: View {
    @Binding var selection: String
    let placeholder: String
    let recommended: [String]
    let all: [String]
    let presets: [String]
    let recommendedTitle: String
    let onFetch: () -> Void

    private var primaryOptions: [String] {
        if !recommended.isEmpty { return recommended }
        if !all.isEmpty { return Array(all.prefix(25)) }
        return presets
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $selection)
                .textFieldStyle(.roundedBorder)

            Menu {
                Section(recommended.isEmpty && all.isEmpty ? "常用模型（点「获取模型」拉取账号真实列表）" : recommendedTitle) {
                    ForEach(primaryOptions, id: \.self) { model in
                        Button {
                            selection = model
                        } label: {
                            if selection == model {
                                Label(model, systemImage: "checkmark")
                            } else {
                                Text(model)
                            }
                        }
                    }
                }

                if all.count > primaryOptions.count {
                    Divider()
                    Menu("查看全部可用模型（\(all.count) 个）") {
                        ForEach(all, id: \.self) { model in
                            Button {
                                selection = model
                            } label: {
                                if selection == model {
                                    Label(model, systemImage: "checkmark")
                                } else {
                                    Text(model)
                                }
                            }
                        }
                    }
                }

                Divider()
                Button {
                    onFetch()
                } label: {
                    Label("立即刷新模型列表", systemImage: "arrow.clockwise")
                }
            } label: {
                Text(all.isEmpty ? "选模型" : "选模型 (\(all.count))")
                    .font(.caption)
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
        }
    }
}
