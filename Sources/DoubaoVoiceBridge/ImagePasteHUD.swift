import AppKit

final class ImagePasteHUD {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var dismissal: DispatchWorkItem?

    init() {
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.backgroundColor = NSColor(white: 0.10, alpha: 0.95).cgColor
        panel.contentView = view
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.isSelectable = false
        view.addSubview(icon)
        view.addSubview(label)
    }

    func show(_ message: String, error: Bool = false, waiting: Bool = false) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        dismissal?.cancel()
        let cancelled = message.contains("取消")
        let symbol = waiting ? "arrow.triangle.2.circlepath" : cancelled ? "pause.circle.fill" :
            error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = waiting ? .systemCyan : cancelled ? .systemOrange : error ? .systemRed : .systemGreen
        label.stringValue = message
        let area = screen.visibleFrame
        let width = min(420, area.width - 96, ceil(label.intrinsicContentSize.width) + 2)
        let height = ceil(label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 500)).height)
        let size = NSSize(width: width + 64, height: height + 28)
        panel.setFrame(NSRect(x: round(area.midX - size.width / 2), y: area.maxY - size.height - 36,
                              width: size.width, height: size.height), display: true)
        icon.frame = NSRect(x: 15, y: round(size.height / 2 - 10), width: 20, height: 20)
        label.frame = NSRect(x: 44, y: 14, width: width, height: height)
        panel.orderFrontRegardless()
        if !waiting {
            let hide = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
            dismissal = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 5 : 3), execute: hide)
        }
    }
}
