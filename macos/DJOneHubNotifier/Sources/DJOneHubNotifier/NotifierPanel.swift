import AppKit
import SwiftUI

@MainActor
final class NotifierPanel {
    private let panel: NSPanel
    private var hostingView: NSHostingView<AnyView>?
    var contactStore: ContactStore?
    var appSettings: AppSettings?
    private var autoHideWorkItem: DispatchWorkItem?
    private var lastMeasuredSize: CGSize?
    private var userMoved = false
    private var positioningProgrammatically = false
    private var moveObserver: NSObjectProtocol?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 310, height: 162),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        // macOS 26 对全透明窗口有渲染 bug，用接近不透明的 alpha 规避，
        // 视觉上仍保持透明圆角浮层效果（内容自带圆角与材质背景）。
        panel.backgroundColor = .white.withAlphaComponent(0.000001)
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.positioningProgrammatically else { return }
                self.userMoved = true
            }
        }
    }

    deinit {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
    }

    func show(
        _ content: PanelContent,
        moduleName: String? = nil,
        onReject: @escaping () -> Void,
        onAnswer: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        autoHideWorkItem?.cancel()
        lastMeasuredSize = nil
        if !panel.isVisible {
            userMoved = false
        }
        // 探测尺寸：给出最大宽度与充足高度（含阴影外边距），让 SwiftUI 按内容实际排版后再收敛到测量值。
        let probe: NSSize
        switch content {
        case .incoming:
            probe = NSSize(width: 344, height: 264)
        case .sms:
            probe = NSSize(width: 310, height: 84)
        case .missed, .error:
            probe = NSSize(width: 310, height: 100)
        case .idle:
            probe = NSSize(width: 310, height: 84)
        }
        let store = contactStore ?? ContactStore()
        // 弹窗外观跟随 App 的「外观」设置（浅色/深色/跟随系统），避免始终深色
        let root = AnyView(
            NotifierView(
                content: content,
                moduleName: moduleName,
                onReject: onReject,
                onAnswer: onAnswer,
                onOpen: onOpen,
                onSizeChange: { [weak self] size in
                    self?.applyMeasuredSize(size)
                }
            )
            .environmentObject(store)
            .preferredColorScheme(appSettings?.appearance.colorScheme)
        )
        switch appSettings?.appearance {
        case .light:
            panel.appearance = NSAppearance(named: .aqua)
        case .dark:
            panel.appearance = NSAppearance(named: .darkAqua)
        default:
            panel.appearance = nil
        }
        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(origin: .zero, size: probe)
        hostingView.layoutSubtreeIfNeeded()
        self.hostingView = hostingView
        panel.contentView = hostingView
        let size = lastMeasuredSize.map {
            NSSize(width: ceil($0.width), height: ceil($0.height))
        } ?? probe
        resizePreservingPosition(to: size)
        panel.orderFrontRegardless()

        if !content.isCall {
            let work = DispatchWorkItem { [weak self] in
                self?.hide()
            }
            autoHideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        }
    }

    /// 用 SwiftUI 实际排版出的内容尺寸收敛弹窗大小，去掉固定高度留下的留白，
    /// 并保留用户拖动后的位置，不强制拉回右上角。
    private func applyMeasuredSize(_ size: CGSize) {
        guard size.width >= 40, size.height >= 24 else { return }
        let rounded = NSSize(width: ceil(size.width), height: ceil(size.height))
        lastMeasuredSize = rounded
        guard rounded != panel.frame.size else { return }
        resizePreservingPosition(to: rounded)
    }

    private func resizePreservingPosition(to size: NSSize) {
        positioningProgrammatically = true
        defer { positioningProgrammatically = false }
        if userMoved {
            let oldFrame = panel.frame
            let newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.maxY - size.height)
            panel.setFrame(NSRect(origin: newOrigin, size: size), display: true)
        } else {
            panel.setContentSize(size)
            position(size: size)
        }
    }

    func hide() {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        userMoved = false
        panel.orderOut(nil)
    }

    func saveSnapshot(to url: URL) throws {
        guard let view = panel.contentView else {
            return
        }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            return
        }
        try data.write(to: url, options: .atomic)
    }

    private func position(size: NSSize) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return
        }
        // Account for NotifierView's 12pt outer shadow padding so the card still sits 24pt from screen edges.
        let origin = NSPoint(
            x: visible.maxX - size.width - 12,
            y: visible.maxY - size.height - 12
        )
        panel.setFrameOrigin(origin)
    }
}
