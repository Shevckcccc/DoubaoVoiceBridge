import AppKit

enum ImageTests {
    static func run() -> [String] {
        let main = ScreenshotWindowInfo(title: "", size: CGSize(width: 1440, height: 900),
                                        isFloatingOverlay: true, isMain: true)
        let displays = ["显示屏 1"]
        func select(_ windows: [ScreenshotWindowInfo], _ entries: [String]) -> Int? {
            ScreenshotWindowSelection.unlabeledIndex(windows: windows, displayMenuEntries: entries,
                                                     forImageShortcut: true)
        }
        var overlay = main
        overlay.isMain = false
        guard select([main], displays) == 0, select([overlay], displays) == nil,
              select([main, overlay], displays) == nil, select([main], displays + displays) == nil,
              ScreenshotWindowSelection.unlabeledIndex(windows: [main], displayMenuEntries: displays) == nil
        else { return ["UU shortcut floating control window selection"] }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("blob:https://example.invalid/demo", forType: .string)
        guard !ClipboardImage.available(board) else { return ["plain text intercepted"] }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        do { try bitmap.representation(using: .jpeg, properties: [:])!.write(to: file) }
        catch { return ["temporary JPEG"] }
        board.clearContents()
        board.writeObjects([file as NSURL])
        guard let png = ClipboardImage.images(board)?.first, NSBitmapImageRep(data: png)?.pixelsWide == 4 else {
            return ["Finder JPEG"]
        }
        board.clearContents()
        board.setData(png, forType: .png)
        board.setString("<img src='blob:invalid'>", forType: .html)
        guard ClipboardImage.images(board)?.count == 1 else { return ["PNG with HTML"] }
        let item = ClipboardImage.item(png: png, tiff: bitmap.tiffRepresentation!)
        guard Set(item.types) == [.png, .tiff] else { return ["non-image clipboard representation"] }
        let generation = board.changeCount
        board.clearContents()
        board.setData(png, forType: .png)
        guard ClipboardImage.matches(board, generation: generation, png: png) else { return ["rewritten PNG"] }
        board.clearContents()
        board.setData(NSBitmapImageRep(data: png)!.tiffRepresentation!, forType: .tiff)
        guard ClipboardImage.matches(board, generation: generation, png: png) else { return ["equivalent TIFF"] }
        board.setString("new text", forType: .string)
        guard !ClipboardImage.matches(board, generation: generation, png: png) else { return ["mixed clipboard"] }
        board.clearContents()
        let changed = bitmap
        changed.bitmapData![0] = bitmap.bitmapData![0] > 127 ? 0 : 255
        board.setData(changed.representation(using: .png, properties: [:])!, forType: .png)
        guard !ClipboardImage.matches(board, generation: generation, png: png) else { return ["changed pixel"] }
        board.clearContents()
        board.setString("new text", forType: .string)
        guard !ClipboardImage.matches(board, generation: generation, png: png) else { return ["new text"] }
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true) else { return ["key event"] }
        event.flags = .maskCommand
        guard !ImageBridge.isPaste(event) else { return ["ordinary command V intercepted"] }
        event.flags.insert(.maskShift)
        guard ImageBridge.isPaste(event) else { return ["shift command V"] }
        event.flags.insert(.maskControl)
        guard !ImageBridge.isPaste(event) else { return ["other shortcut"] }
        event.flags.remove(.maskControl)
        event.setIntegerValueField(.eventSourceUserData, value: ControlHoldMonitor.syntheticEventMarker)
        guard !ImageBridge.isPaste(event) else { return ["paste recursion"] }
        board.clearContents()
        let second = file.deletingPathExtension().appendingPathExtension("png")
        let third = file.deletingPathExtension().appendingPathExtension("tiff")
        defer { try? FileManager.default.removeItem(at: second); try? FileManager.default.removeItem(at: third) }
        do {
            try png.write(to: second)
            try bitmap.tiffRepresentation!.write(to: third)
        } catch { return ["temporary image files"] }
        board.writeObjects([file, second, third] as [NSURL])
        guard ClipboardImage.images(board)?.count == 3 else { return ["three image files"] }
        board.clearContents()
        board.writeObjects([file, file.appendingPathExtension("txt")] as [NSURL])
        guard !ClipboardImage.available(board) else { return ["mixed files"] }
        return []
    }
}
