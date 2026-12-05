import AppKit
import Carbon

// 집중 영역을 고르는 동안에만 마우스를 받는 어두운 막.
final class SelectionView: NSView {
    var onSelect: ((NSRect) -> Void)?
    private var start: NSPoint?
    private var selection = NSRect.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, end.x), y: min(start.y, end.y),
                           width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // 클릭이나 아주 작은 드래그는 무시하고 다시 그리게 둔다.
        if selection.width >= 20, selection.height >= 20 {
            onSelect?(selection)
        } else {
            selection = .zero
            needsDisplay = true
        }
        start = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        guard !selection.isEmpty else { return }
        // 완전히 투명하면 마우스가 통과하므로 아주 옅게 남긴다.
        NSColor.white.withAlphaComponent(0.05).setFill()
        selection.fill(using: .copy)
        NSColor.white.setStroke()
        NSBezierPath(rect: selection).stroke()
    }
}

final class ReadingLine: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let line = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: true
    )
    private let toggle = NSMenuItem(title: "읽기 가이드", action: #selector(toggleLine), keyEquivalent: "")
    private let pin = NSMenuItem(title: "읽기선 고정", action: #selector(togglePin), keyEquivalent: "")
    private let defaults = UserDefaults.standard
    private var selectionPanels: [NSPanel] = []
    private var blurPanel: NSPanel?
    private var blurDim: NSView?
    private var blurDensity = 0.5  // 0 옅게 ~ 1 짙게
    private var modifierTimer: Timer?
    private var modifiersSince: TimeInterval?
    private var awaitingModifierRelease = false
    private var escapeKey: EventHotKeyRef?
    private var heldEscapeKey: EventHotKeyRef?  // 드래그 직후 ⌃⌥를 누른 채 누르는 Esc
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
        blurDensity = defaults.object(forKey: "blurDensity") as? Double ?? 0.5

        line.isOpaque = false
        line.hasShadow = false
        line.ignoresMouseEvents = true
        line.hidesOnDeactivate = false
        // 집중 영역의 블러(.floating)보다 위에 그린다.
        line.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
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
        addDensitySlider(to: menu)
        // action이 없는 항목은 비활성 안내 문구로 보인다.
        menu.addItem(withTitle: "집중 영역: ⌃⌥ 누른 채 드래그, Esc 해제", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        installShortcuts()
        NotificationCenter.default.addObserver(
            self, selector: #selector(endFocus),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // 전역 키 이벤트 감시는 손쉬운 사용 권한이 필요해서, 권한 없이 읽을 수 있는 상태를 주기적으로 확인한다.
        let poll = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(pollModifiers), userInfo: nil, repeats: true)
        RunLoop.main.add(poll, forMode: .common)
        modifierTimer = poll
        updateVisibility()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        modifierTimer?.invalidate()
        endFocus()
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
            case 4: delegate.endFocus()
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

    private func addDensitySlider(to menu: NSMenu) {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 46))
        let label = NSTextField(labelWithString: "블러 농도")
        label.font = .menuFont(ofSize: 0)
        label.frame = NSRect(x: 14, y: 24, width: 212, height: 18)
        let slider = NSSlider(value: blurDensity, minValue: 0, maxValue: 1,
                              target: self, action: #selector(changeDensity(_:)))
        slider.frame = NSRect(x: 14, y: 3, width: 212, height: 20)
        slider.setAccessibilityLabel("블러 농도")
        view.addSubview(label)
        view.addSubview(slider)
        menu.addItem(withTitle: "블러 농도", action: nil, keyEquivalent: "").view = view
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

    @objc private func pollModifiers() {
        handleModifiers(NSEvent.modifierFlags, mouseDown: NSEvent.pressedMouseButtons != 0,
                        now: ProcessInfo.processInfo.systemUptime)
    }

    func handleModifiers(_ flags: NSEvent.ModifierFlags, mouseDown: Bool, now: TimeInterval) {
        guard flags.intersection([.control, .option, .command, .shift]) == [.control, .option] else {
            modifiersSince = nil
            awaitingModifierRelease = false
            // 드래그 중에 키를 먼저 떼면 마우스를 놓을 때까지 기다린다.
            if !mouseDown { endSelection() }
            return
        }
        guard selectionPanels.isEmpty, !awaitingModifierRelease, !mouseDown else { return }
        let since = modifiersSince ?? now
        modifiersSince = since
        // ⌃⌥⌘ 단축키를 누르는 도중에 화면이 깜빡이지 않게 잠깐 기다린다.
        if now - since >= 0.15 { beginSelection() }
    }

    private func beginSelection() {
        // 어느 모니터에서든 드래그할 수 있게 화면마다 선택 막을 띄운다.
        for screen in NSScreen.screens {
            let panel = makeFocusPanel(frame: screen.frame)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onSelect = { [weak self] rect in self?.blur(screen: screen, except: rect) }
            panel.contentView = view
            panel.orderFrontRegardless()
            selectionPanels.append(panel)
        }
    }

    private func endSelection() {
        for panel in selectionPanels { panel.orderOut(nil) }
        selectionPanels = []
    }

    @objc private func endFocus() {
        endSelection()
        blurPanel?.orderOut(nil)
        blurPanel = nil
        blurDim = nil
        if let escapeKey { UnregisterEventHotKey(escapeKey) }
        escapeKey = nil
        if let heldEscapeKey { UnregisterEventHotKey(heldEscapeKey) }
        heldEscapeKey = nil
        // 키를 누른 채 해제해도 선택 막이 바로 다시 뜨지 않게 한다.
        awaitingModifierRelease = true
    }

    private func blur(screen: NSScreen, except hole: NSRect) {
        endSelection()
        awaitingModifierRelease = true
        // Esc가 유일한 해제 방법이므로 등록하지 못하면 블러를 켜지 않는다.
        if escapeKey == nil {
            let result = RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x524C494E, id: 4),
                                             GetApplicationEventTarget(), 0, &escapeKey)
            guard result == noErr, hotKeyHandler != nil else {
                NSSound.beep()
                endFocus()
                return
            }
            RegisterEventHotKey(UInt32(kVK_Escape), UInt32(controlKey | optionKey),
                                EventHotKeyID(signature: 0x524C494E, id: 4),
                                GetApplicationEventTarget(), 0, &heldEscapeKey)
        }
        let bounds = NSRect(origin: .zero, size: screen.frame.size)
        let mask = NSImage(size: bounds.size, flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            hole.fill(using: .clear)
            return true
        }
        let effect = NSVisualEffectView(frame: bounds)
        effect.material = .fullScreenUI
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = mask
        // maskImage는 하위 뷰를 가리지 않으므로 어둡게 덮는 층에도 같은 모양을 쓴다.
        let dim = NSImageView(frame: bounds)
        dim.image = mask
        let content = NSView(frame: bounds)
        content.addSubview(effect)
        content.addSubview(dim)
        let panel = makeFocusPanel(frame: screen.frame)
        panel.ignoresMouseEvents = true
        panel.contentView = content
        blurPanel?.orderOut(nil)
        blurPanel = panel
        blurDim = dim
        applyBlurDensity()
        panel.orderFrontRegardless()
    }

    @objc private func changeDensity(_ slider: NSSlider) {
        blurDensity = slider.doubleValue
        defaults.set(blurDensity, forKey: "blurDensity")
        applyBlurDensity()
    }

    // shortcut: 시스템 블러는 반경을 바꿀 수 없어 투명도와 어둡기로 조절한다. 반경 조절이 필요하면 화면 캡처 방식이 필요하다.
    private func applyBlurDensity() {
        // 가운데까지는 블러가 진해지고, 그 뒤로는 어둡기가 더해진다. 최솟값에서도 박스는 구분되게 남긴다.
        blurPanel?.alphaValue = min(1, 0.3 + blurDensity * 1.4)
        blurDim?.alphaValue = max(0, blurDensity - 0.5) * 1.4
    }

    private func makeFocusPanel(frame: NSRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = line.collectionBehavior
        return panel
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
