import AppKit
import Carbon.HIToolbox

final class ImageBridge {
    var report: (String, Bool) -> Void = { _, _ in }
    var viaUU: (ScreenshotDestination, Int) -> Void = { _, _ in }
    private var tap: CFMachPort?
    private var swallowed = false

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        swallowed = false
    }

    func start() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                let owner = Unmanaged<ImageBridge>.fromOpaque(context!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                } else if owner.consume(type, event) { return nil }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else { report("图片 ⇧⌘V 需要辅助功能和输入监控权限", true); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    static func isPaste(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V) &&
        event.getIntegerValueField(.eventSourceUserData) != ControlHoldMonitor.syntheticEventMarker &&
        event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn]) == [.maskShift, .maskCommand]
    }

    private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V),
              event.getIntegerValueField(.eventSourceUserData) != ControlHoldMonitor.syntheticEventMarker else { return false }
        if type == .keyUp { defer { swallowed = false }; return swallowed }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return swallowed }
        swallowed = false
        guard Self.isPaste(event),
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppDelegate.uuRemoteBundleIdentifier else { return false }
        let generation = NSPasteboard.general.changeCount
        guard ClipboardImage.available(.general) else { return false }
        swallowed = true
        // Resolve AX windows and decode outside the event tap.
        DispatchQueue.main.async {
            guard let target = ScreenshotDestination.resolve(forImageShortcut: true), target.stillFocused(),
                  generation == NSPasteboard.general.changeCount else {
                self.report("图片未粘贴，请确认 UU 画面和剪贴板", true)
                NSSound.beep()
                return
            }
            self.viaUU(target, generation)
        }
        return true
    }
}
