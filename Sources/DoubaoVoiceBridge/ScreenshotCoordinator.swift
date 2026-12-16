import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os.log

// Image-only addition. Voice capture, transcription and text delivery stay unchanged.
enum ScreenshotPolicy {
    static let maximumPNGBytes = 16 * 1024 * 1024
    static let maximumPixels = 32_000_000
    static func syncDelay(bytes: Int) -> TimeInterval {
        min(15, 10 + Double(bytes) / 1_048_576)
    }
    static func canPaste(sameClipboard: Bool, sameProcess: Bool, sameWindow: Bool) -> Bool {
        sameClipboard && sameProcess && sameWindow
    }
}

struct ScreenshotWindowInfo {
    let title: String
    let size: CGSize
    var isFloatingOverlay = false
    var isMain = false

    var isUnlabeledLargeWindow: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && size.width >= 320 && size.height >= 200
    }

    var isUnlabeledContent: Bool {
        isUnlabeledLargeWindow && !isFloatingOverlay
    }
}

enum ScreenshotWindowSelection {
    // Fullscreen UU hides the display label with its toolbar. Its Window menu
    // still lists connected displays. Never guess between devices or windows.
    static func unlabeledIndex(windows: [ScreenshotWindowInfo], displayMenuEntries: [String],
                               forImageShortcut: Bool = false) -> Int? {
        guard displayMenuEntries.count == 1 else { return nil }
        // UU can embed its floating control in the only main window. The
        // shortcut also checks exact foreground focus before staging the image.
        if forImageShortcut, windows.count == 1, windows[0].isMain,
           windows[0].isUnlabeledLargeWindow { return 0 }
        let candidates = windows.indices.filter { windows[$0].isUnlabeledContent }
        if candidates.count == 1 { return candidates[0] }
        let main = candidates.filter { windows[$0].isMain }
        return main.count == 1 ? main[0] : nil
    }
}

enum ScreenshotFocusPolicy {
    static func accepts(frontmost: Bool, exactWindow: Bool, floatingOverlay: Bool,
                        sameResolvedTarget: Bool) -> Bool {
        frontmost && (exactWindow || (floatingOverlay && sameResolvedTarget))
    }
}

final class ScreenshotDestination {
    let application: NSRunningApplication
    let window: AXUIElement
    let label: String
    init(application: NSRunningApplication, window: AXUIElement, label: String) {
        self.application = application; self.window = window; self.label = label
    }
    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    static func screenLabel(_ element: AXUIElement, depth: Int = 0) -> String? {
        guard depth < 7 else { return nil }
        for name in [kAXValueAttribute, kAXTitleAttribute] {
            if let text = attribute(element, name) as? String,
               text.hasPrefix("显示屏"), text.count < 120 { return text }
        }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in children.prefix(80) {
            if let label = screenLabel(child, depth: depth + 1) { return label }
        }
        return nil
    }
    static func windowInfo(_ element: AXUIElement) -> ScreenshotWindowInfo {
        let title = attribute(element, kAXTitleAttribute) as? String ?? ""
        var size = CGSize.zero
        if let raw = attribute(element, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
            let value = unsafeDowncast(raw, to: AXValue.self)
            if AXValueGetType(value) == .cgSize { AXValueGetValue(value, .cgSize, &size) }
        }
        return ScreenshotWindowInfo(title: title, size: size,
            isFloatingOverlay: containsFloatingControl(element))
    }
    static func containsFloatingControl(_ element: AXUIElement, depth: Int = 0) -> Bool {
        guard depth < 7 else { return false }
        if attribute(element, kAXRoleAttribute) as? String == kAXImageRole {
            for name in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute, kAXIdentifierAttribute] {
                if let value = attribute(element, name) as? String,
                   value.contains("floating ball image") { return true }
            }
        }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.prefix(80).contains { containsFloatingControl($0, depth: depth + 1) }
    }
    static func displayMenuEntries(_ element: AXUIElement, depth: Int = 0) -> [String] {
        guard depth < 8 else { return [] }
        if attribute(element, kAXRoleAttribute) as? String == kAXMenuItemRole,
           let title = attribute(element, kAXTitleAttribute) as? String,
           title.hasPrefix("显示屏"), title.count < 120 {
            return [title]
        }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.prefix(100).flatMap { displayMenuEntries($0, depth: depth + 1) }
    }
    static func resolve(forImageShortcut: Bool = false) -> ScreenshotDestination? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == AppDelegate.uuRemoteBundleIdentifier && !$0.isTerminated
        }) else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        if let raw = attribute(element, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let focused = unsafeDowncast(raw, to: AXUIElement.self)
            if let label = screenLabel(focused) { return ScreenshotDestination(application: app, window: focused, label: label) }
        }
        // A single connected remote screen is unambiguous, even when the UU home or terminal is frontmost.
        let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let screens = windows.compactMap { w -> ScreenshotDestination? in
            guard let label = screenLabel(w) else { return nil }
            return ScreenshotDestination(application: app, window: w, label: label)
        }
        if screens.count == 1 { return screens[0] }
        guard screens.isEmpty else { return nil }
        var entries: [String] = []
        if let rawMenu = attribute(element, kAXMenuBarAttribute),
           CFGetTypeID(rawMenu) == AXUIElementGetTypeID() {
            entries = displayMenuEntries(unsafeDowncast(rawMenu, to: AXUIElement.self))
        }
        let mainWindow = attribute(element, kAXMainWindowAttribute)
        let infos = windows.map { window -> ScreenshotWindowInfo in
            var info = windowInfo(window)
            if let mainWindow { info.isMain = CFEqual(mainWindow, window) }
            return info
        }
        let contentCount = infos.filter(\.isUnlabeledContent).count
        let largeCount = infos.filter { $0.size.width >= 320 && $0.size.height >= 200 }.count
        let emptyTitleCount = infos.filter { $0.title.isEmpty }.count
        let overlayCount = infos.filter(\.isFloatingOverlay).count
        let mainCount = infos.filter(\.isMain).count
        Logger(subsystem: "com.lyp.DoubaoVoiceBridge", category: "screenshot").notice(
            "UU destination candidates windows=\(windows.count) labeled=\(screens.count) displayMenuEntries=\(entries.count) unlabeledContent=\(contentCount) large=\(largeCount) emptyTitle=\(emptyTitleCount) overlay=\(overlayCount) main=\(mainCount)"
        )
        guard let index = ScreenshotWindowSelection.unlabeledIndex(
            windows: infos, displayMenuEntries: entries, forImageShortcut: forImageShortcut
        ) else { return nil }
        return ScreenshotDestination(application: app, window: windows[index], label: entries[0])
    }
    func activate() {
        application.activate(options: [.activateIgnoringOtherApps])
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
    func stillFocused() -> Bool {
        guard !application.isTerminated,
              let current = Self.attribute(AXUIElementCreateApplication(application.processIdentifier), kAXFocusedWindowAttribute)
        else { return false }
        guard CFGetTypeID(current) == AXUIElementGetTypeID() else { return false }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
        let exact = CFEqual(window, current)
        let info = Self.windowInfo(unsafeDowncast(current, to: AXUIElement.self))
        var sameResolvedTarget = false
        // UU may make its floating overlay both focused and main. Re-resolve
        // the unique remote content and require the original window identity.
        if !exact, info.isFloatingOverlay, let resolved = Self.resolve() {
            sameResolvedTarget = resolved.application.processIdentifier == application.processIdentifier
                && CFEqual(resolved.window, window)
        }
        Logger(subsystem: "com.lyp.DoubaoVoiceBridge", category: "screenshot").notice(
            "UU image focus frontmost=\(frontmost) exactWindow=\(exact) floatingOverlay=\(info.isFloatingOverlay) sameResolvedTarget=\(sameResolvedTarget)"
        )
        return ScreenshotFocusPolicy.accepts(frontmost: frontmost, exactWindow: exact,
            floatingOverlay: info.isFloatingOverlay, sameResolvedTarget: sameResolvedTarget)
    }
}

final class ScreenshotCoordinator: NSObject {
    var canStart: () -> Bool = { false }
    var onStatusChange: ((String, Bool) -> Void)?
    private(set) var isBusy = false
    private let logger = Logger(subsystem: "com.lyp.DoubaoVoiceBridge", category: "screenshot")
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var captureProcess: Process?
    private var capturedPNG: Data?
    private var clipboardSnapshot: PasteboardSnapshot?
    private var ownClipboardCount: Int?
    private var panel: NSWindow?
    private var statusLabel: NSTextField?
    private var status = "先在远端点好输入框，再切回本机要截图的内容。"

    func start() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data,
                  HotKeyEvent.matches(event, signature: 0x44564253, id: 2)
            else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<ScreenshotCoordinator>.fromOpaque(data).takeUnretainedValue()
            owner.logger.notice("Screenshot shortcut received")
            DispatchQueue.main.async { owner.beginCapture() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { report("截图快捷键注册失败，可从菜单打开。", error: true); return }
        let hotKeyID = EventHotKeyID(signature: 0x44564253, id: 2)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(optionKey | shiftKey), hotKeyID,
                                        GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { report("⌥⇧S 已被占用，可使用菜单中的截图按钮。", error: true) }
        logger.notice("Screenshot shortcut registration status=\(status)")
    }
    func prepareForTermination() {
        captureProcess?.terminate()
        restoreClipboardIfUnchanged()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
    private func report(_ message: String, error: Bool = false) {
        status = message
        statusLabel?.stringValue = message
        statusLabel?.textColor = error ? .systemRed : .secondaryLabelColor
        onStatusChange?(message, error)
    }
    @objc func showTools() {
        if panel == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 255),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "远控截图"
            window.isReleasedWhenClosed = false
            let title = NSTextField(labelWithString: "截图后粘贴到另一台 Mac · 不自动发送")
            title.font = .systemFont(ofSize: 17, weight: .semibold)
            let help = NSTextField(wrappingLabelWithString: "先在 UU 远端选好输入框，再回到本机。按 ⌥⇧S 框选截图，松开鼠标后自动粘贴；Esc 取消。左 Control 语音输入保持原样。")
            let state = NSTextField(wrappingLabelWithString: status)
            state.font = .systemFont(ofSize: 12)
            state.textColor = .secondaryLabelColor
            statusLabel = state
            let capture = NSButton(title: "开始截图（⌥⇧S）", target: self, action: #selector(beginCapture))
            let clipboard = NSButton(title: "粘贴剪贴板中的图片（UU 中按 ⇧⌘V）", target: self, action: #selector(pasteClipboardImage))
            let retry = NSButton(title: "重新粘贴上一张截图", target: self, action: #selector(retryLastImage))
            let stack = NSStackView(views: [title, help, capture, clipboard, retry, state])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            window.contentView?.addSubview(stack)
            if let view = window.contentView {
                NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22),
                    stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22),
                    stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 22)])
            }
            window.center(); panel = window
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
    private func acquireDestination() -> ScreenshotDestination? {
        guard !isBusy, canStart() else {
            report("正在听写或传送内容，请完成后再截图。", error: true); return nil
        }
        guard AXIsProcessTrusted(), let target = ScreenshotDestination.resolve() else {
            report("请先打开 UU 的远端屏幕并点好输入框，再使用截图。", error: true); showTools(); return nil
        }
        return target
    }
    @objc func beginCapture() {
        guard let target = acquireDestination() else { return }
        guard CGPreflightScreenCaptureAccess() else {
            report("缺少录屏权限：请在系统设置的“录屏与系统录音”中开启远控听写，并重新打开本应用。", error: true)
            logger.error("Capture blocked before launch: screen recording permission missing")
            showTools()
            return
        }
        isBusy = true; panel?.orderOut(nil)
        report("请框选本机截图区域；Esc 取消。")
        waitForModifiers(deadline: Date().addingTimeInterval(3)) { [weak self] in
            self?.launchCapture(to: target)
        }
    }
    private func waitForModifiers(deadline: Date, action: @escaping () -> Void) {
        let flags: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        if CGEventSource.flagsState(.combinedSessionState).intersection(flags).isEmpty { action(); return }
        guard Date() < deadline else { isBusy = false; report("请松开快捷键后重试。", error: true); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForModifiers(deadline: deadline, action: action)
        }
    }
    private func launchCapture(to target: ScreenshotDestination) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dvb-screenshot-" + UUID().uuidString)
        let file = dir.appendingPathComponent("capture.png")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", "-t", "png", file.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            captureProcess = process
            process.terminationHandler = { [weak self] process in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.captureProcess = nil
                    defer { try? FileManager.default.removeItem(at: dir) }
                    guard process.terminationStatus == 0 else {
                        self.isBusy = false
                        self.report("系统截图失败。请检查录屏权限，并重新打开远控听写；本次没有粘贴。", error: true)
                        self.logger.error("System capture failed status=\(process.terminationStatus)")
                        self.showTools()
                        return
                    }
                    guard let png = try? Data(contentsOf: file), !png.isEmpty else {
                        self.isBusy = false
                        self.report("截图已取消或未取得图片；没有粘贴任何内容。")
                        self.logger.notice("Capture ended without image; no paste")
                        return
                    }
                    self.deliver(png, to: target)
                }
            }
            try process.run()
        } catch {
            captureProcess = nil; isBusy = false
            try? FileManager.default.removeItem(at: dir)
            report("无法启动系统截图：\(error.localizedDescription)", error: true)
        }
    }
    @objc func pasteClipboardImage() {
        guard let target = acquireDestination() else { return }
        pasteImage(to: target, generation: NSPasteboard.general.changeCount, activate: true)
    }
    func pasteImage(to target: ScreenshotDestination, generation: Int, activate: Bool = false) {
        guard !isBusy, canStart() else { NSSound.beep(); return }
        guard let images = ClipboardImage.images(.general), generation == NSPasteboard.general.changeCount else {
            report("图片读取失败、总大小超过 96 MiB 或剪贴板已变化，请分批重新复制。", error: true); return
        }
        isBusy = true; deliver(images[0], to: target, originalCount: generation, activate: activate, remaining: images.dropFirst(), total: images.count)
    }
    @objc func retryLastImage() {
        guard let target = acquireDestination() else { return }
        guard let png = capturedPNG else { report("还没有可重试的截图。", error: true); return }
        isBusy = true; deliver(png, to: target)
    }
    private func deliver(_ png: Data, to target: ScreenshotDestination, originalCount: Int? = nil, activate: Bool = true,
                         remaining: ArraySlice<Data> = [], total: Int = 1) {
        guard png.count <= ScreenshotPolicy.maximumPNGBytes,
              let image = NSBitmapImageRep(data: png), image.pixelsWide > 0, image.pixelsHigh > 0,
              image.pixelsWide * image.pixelsHigh <= ScreenshotPolicy.maximumPixels,
              let tiff = image.tiffRepresentation else {
            isBusy = false; report("截图过大或格式不可用，请缩小截图区域。", error: true); showTools(); return
        }
        let pasteboard = NSPasteboard.general
        // A copied photo can include both compressed PNG and full-resolution TIFF.
        let backupLimit = (originalCount == nil ? 16 : 96) * 1024 * 1024
        guard let snapshot = PasteboardSnapshot.capture(from: pasteboard, limit: backupLimit) else {
            isBusy = false; report("原剪贴板内容较大，无法安全备份；本次没有覆盖。", error: true); showTools(); return
        }
        guard activate || target.stillFocused(),
              originalCount == nil || originalCount == pasteboard.changeCount else {
            isBusy = false; report("焦点或剪贴板已变化，已取消图片粘贴。", error: true); return
        }
        capturedPNG = png
        clipboardSnapshot = snapshot
        let item = ClipboardImage.item(png: png, tiff: tiff)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            snapshot.restore(to: pasteboard); clipboardSnapshot = nil; isBusy = false
            report("写入图片剪贴板失败。", error: true); return
        }
        ownClipboardCount = pasteboard.changeCount
        let generation = pasteboard.changeCount
        panel?.orderOut(nil)
        if activate { target.activate() }
        let progress = total > 1 ? " \(total - remaining.count)/\(total)" : ""
        let delay = ScreenshotPolicy.syncDelay(bytes: png.count)
        report("正在同步图片\(progress)，约 \(Int(delay.rounded())) 秒后粘贴，请保持输入框焦点")
        logger.notice("Image staged width=\(image.pixelsWide) height=\(image.pixelsHigh) bytes=\(png.count)")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let focused = target.stillFocused()
            let same = ClipboardImage.matches(pasteboard, generation: generation, png: png)
            if pasteboard.changeCount != generation {
                self.logger.notice("Image clipboard rewritten, matching image=\(same)")
            }
            guard ScreenshotPolicy.canPaste(sameClipboard: same,
                sameProcess: !target.application.isTerminated,
                sameWindow: focused) else {
                self.restoreClipboardIfUnchanged(); self.isBusy = false
                self.report(focused ? "剪贴板内容已变化，已取消自动粘贴。" : "UU 窗口焦点已变化，已取消自动粘贴。", error: true)
                self.logger.notice("Image paste cancelled because target or clipboard changed")
                return
            }
            ClipboardKeyboardPaster.postCommandV { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:

                    self.logger.notice("Image Command-V completed; no Return or send action")
                    // A successful screenshot replaces the clipboard, like native Copy Screenshot.
                    // UU may still be transferring/decoding the image after the key sequence.
                    // A timed restore can overwrite the remote image before the editor consumes it.
                    self.clipboardSnapshot = nil
                    self.ownClipboardCount = nil
                    guard let next = remaining.first else {
                        self.isBusy = false
                        self.report("已执行 \(total) 次图片粘贴，未发送消息。")
                        return
                    }
                    // Let the remote editor consume this image before staging the next.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        guard target.stillFocused(),
                              ClipboardImage.matches(pasteboard, generation: generation, png: png) else {
                            self.isBusy = false
                            self.report("焦点或剪贴板已变化，已取消剩余图片。", error: true)
                            return
                        }
                        self.deliver(next, to: target, originalCount: pasteboard.changeCount, activate: false,
                                     remaining: remaining.dropFirst(), total: total)
                    }
                case .failure(let error):
                    self.restoreClipboardIfUnchanged(); self.isBusy = false
                    self.report(error.localizedDescription, error: true)
                }
            }
        }
    }
    private func restoreClipboardIfUnchanged() {
        if let snapshot = clipboardSnapshot, let count = ownClipboardCount,
           NSPasteboard.general.changeCount == count { snapshot.restore(to: .general) }
        clipboardSnapshot = nil; ownClipboardCount = nil
    }
}
