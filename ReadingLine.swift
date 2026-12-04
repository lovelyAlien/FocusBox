import AppKit
import Carbon

final class ReadingLine: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let line = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: true
    )
    private let toggle = NSMenuItem(title: "읽기 가이드", action: #selector(toggleLine), keyEquivalent: "")
    private let pin = NSMenuItem(title: "읽기선 고정", action: #selector(togglePin), keyEquivalent: "")
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var hotKeyHandler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var enabled = true
    private var anchor: NSPoint?
    private var lastReadingPoint: NSPoint?
    private var band = false
    private var startsAtCursor = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        band = defaults.bool(forKey: "band")
        startsAtCursor = defaults.bool(forKey: "startsAtCursor")

        line.isOpaque = false
        line.hasShadow = false
        line.ignoresMouseEvents = true
        line.hidesOnDeactivate = false
        line.level = .floating
        line.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        updateColor()

        let icon = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: 5, width: 12, height: 1.8),
                         xRadius: 0.9, yRadius: 0.9).fill()
            let cursor = NSBezierPath()
            cursor.move(to: NSPoint(x: 12, y: 5))
            cursor.line(to: NSPoint(x: 12, y: 16))
            cursor.line(to: NSPoint(x: 18, y: 10))
            cursor.line(to: NSPoint(x: 15, y: 10))
            cursor.line(to: NSPoint(x: 16.5, y: 7))
            cursor.line(to: NSPoint(x: 15, y: 6.2))
            cursor.line(to: NSPoint(x: 13.5, y: 9.2))
            cursor.close()
            cursor.fill()
            return true
        }
        icon.isTemplate = true
        status.button?.image = icon
        status.button?.toolTip = "읽기선"
        status.button?.setAccessibilityLabel("읽기선")
        let menu = NSMenu()
        toggle.target = self
        pin.target = self
        menu.addItem(toggle)
        menu.addItem(pin)
        menu.addItem(.separator())
        addOptions(to: menu, title: "표시 방식", labels: ["밑줄", "반투명 띠"],
                   values: [0, 1], selected: band ? 1 : 0, action: #selector(selectStyle(_:)))
        addOptions(to: menu, title: "시작 위치", labels: ["화면 왼쪽 끝", "마우스 커서"],
                   values: [0, 1], selected: startsAtCursor ? 1 : 0, action: #selector(selectStart(_:)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        installShortcuts()
        updateVisibility()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        for key in hotKeys { UnregisterEventHotKey(key) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }

    private func installShortcuts() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x524C494E else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<ReadingLine>.fromOpaque(context).takeUnretainedValue()
            switch key.id {
            case 1: delegate.toggleLine()
            case 2: delegate.togglePin()
            default: return OSStatus(eventNotHandledErr)
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)

        guard result == noErr else { return }
        registerShortcut(id: 1, keyCode: UInt32(kVK_ANSI_L), letter: "L", item: toggle)
        registerShortcut(id: 2, keyCode: UInt32(kVK_ANSI_P), letter: "P", item: pin)
    }

    private func registerShortcut(id: UInt32, keyCode: UInt32, letter: String, item: NSMenuItem) {
        var reference: EventHotKeyRef?
        let result = RegisterEventHotKey(keyCode, UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: 0x524C494E, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        if result == noErr, let reference {
            hotKeys.append(reference)
            item.title += " (⌃⌥⌘\(letter))"
        } else {
            item.title += " (단축키 사용 불가)"
        }
    }

    private func addOptions(to menu: NSMenu, title: String, labels: [String], values: [Int],
                            selected: Int, action: Selector) {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        for (label, value) in zip(labels, values) {
            let option = submenu.addItem(withTitle: label, action: action, keyEquivalent: "")
            option.target = self
            option.tag = value
            option.state = value == selected ? .on : .off
        }
        item.submenu = submenu
    }

    private func check(_ item: NSMenuItem) {
        for option in item.menu?.items ?? [] {
            option.state = option === item ? .on : .off
        }
        updateLine()
    }

    @objc private func selectStyle(_ item: NSMenuItem) {
        band = item.tag == 1
        defaults.set(band, forKey: "band")
        updateColor()
        check(item)
    }

    @objc private func selectStart(_ item: NSMenuItem) {
        startsAtCursor = item.tag == 1
        defaults.set(startsAtCursor, forKey: "startsAtCursor")
        check(item)
    }

    private func updateColor() {
        line.backgroundColor = NSColor.systemBlue.withAlphaComponent(band ? 0.20 : 0.65)
    }

    @objc private func toggleLine() {
        enabled.toggle()
        updateVisibility()
    }

    @objc private func togglePin() {
        if anchor != nil {
            anchor = nil
        } else {
            let cursor = NSEvent.mouseLocation
            let inContent = NSScreen.screens.contains { $0.visibleFrame.contains(cursor) }
            anchor = inContent ? cursor : lastReadingPoint ?? cursor
        }
        pin.state = anchor == nil ? .off : .on
        if !enabled { enabled = true }
        updateVisibility()
    }

    private func updateVisibility() {
        toggle.state = enabled ? .on : .off
        timer?.invalidate()
        timer = nil
        updateLine()
        guard enabled else { return }
        let refresh = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(updateLine), userInfo: nil, repeats: true)
        RunLoop.main.add(refresh, forMode: .common)
        timer = refresh
    }

    @objc private func updateLine() {
        let cursor = NSEvent.mouseLocation
        if NSScreen.screens.contains(where: { $0.visibleFrame.contains(cursor) }) {
            lastReadingPoint = cursor
        }
        if let point = anchor, !NSScreen.screens.contains(where: { $0.frame.contains(point) }) {
            anchor = nil
            pin.state = .off
        }
        let point = anchor ?? cursor
        guard enabled, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
            line.orderOut(nil)
            return
        }

        let bounds = screen.frame
        let scale = screen.backingScaleFactor
        let height: CGFloat = band ? 22 : 2
        let readingX = bounds.minX + ((point.x - bounds.minX) * scale).rounded(.down) / scale
        let x = startsAtCursor ? readingX : bounds.minX
        let right = startsAtCursor ? bounds.maxX : readingX
        let width = right - x
        guard width > 0 else {
            line.orderOut(nil)
            return
        }
        // AppKit's vertical axis points up. Center the band on the reading position.
        let verticalAdjustment = band ? height / 2 : height
        let bottom = ((point.y - verticalAdjustment) * scale).rounded(.down) / scale
        let y = max(bounds.minY, min(bottom, bounds.maxY - height))
        let frame = NSRect(x: x, y: y, width: width, height: height)
        if line.frame != frame { line.setFrame(frame, display: true) }
        if !line.isVisible { line.orderFrontRegardless() }
    }
}

let app = NSApplication.shared
let readingLine = ReadingLine()
app.setActivationPolicy(.accessory)
app.delegate = readingLine
app.run()
