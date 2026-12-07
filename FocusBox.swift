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

// 메뉴와 첫 실행 안내에서 함께 쓴다.
let usageText = """
1. Control(⌃) + Option(⌥) + Command(⌘)을 누른 채
2. 읽을 부분을 마우스로 드래그
3. 끝낼 때는 Esc
다시 드래그하면 영역이 바뀝니다.
"""

final class FocusBox: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let defaults = UserDefaults.standard
    private var selectionPanels: [NSPanel] = []
    private var blurPanel: NSPanel?
    private var blurDim: NSView?
    private var blurDensity = 0.5  // 0 옅게 ~ 1 짙게
    private var modifierTimer: Timer?
    private var modifiersSince: TimeInterval?
    private var awaitingModifierRelease = false
    private var escapeKey: EventHotKeyRef?
    private var heldEscapeKey: EventHotKeyRef?  // 드래그 직후 ⌃⌥⌘를 누른 채 누르는 Esc
    private var hotKeyHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        blurDensity = defaults.object(forKey: "blurDensity") as? Double ?? 0.5

        // 네 모서리 괄호(화면) 안의 또렷한 박스.
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let corners = NSBezierPath()
            corners.lineWidth = 1.6
            corners.lineCapStyle = .round
            corners.lineJoinStyle = .round
            for (x, dx) in [(CGFloat(1.5), CGFloat(4)), (16.5, -4)] {
                for (y, dy) in [(CGFloat(2.5), CGFloat(3.5)), (15.5, -3.5)] {
                    corners.move(to: NSPoint(x: x + dx, y: y))
                    corners.line(to: NSPoint(x: x, y: y))
                    corners.line(to: NSPoint(x: x, y: y + dy))
                }
            }
            corners.stroke()
            NSBezierPath(roundedRect: NSRect(x: 5, y: 6.5, width: 8, height: 5), xRadius: 1, yRadius: 1).fill()
            return true
        }
        icon.isTemplate = true
        status.button?.image = icon
        status.button?.toolTip = "FocusBox"
        status.button?.setAccessibilityLabel("FocusBox")
        let menu = NSMenu()
        addUsage(to: menu)
        menu.addItem(.separator())
        addDensitySlider(to: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        installEscapeHandler()
        NotificationCenter.default.addObserver(
            self, selector: #selector(endFocus),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // 전역 키 이벤트 감시는 손쉬운 사용 권한이 필요해서, 권한 없이 읽을 수 있는 상태를 주기적으로 확인한다.
        let poll = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(pollModifiers), userInfo: nil, repeats: true)
        RunLoop.main.add(poll, forMode: .common)
        modifierTimer = poll
        // 창이 없는 앱이라 처음에는 실행됐는지, 어떻게 쓰는지 알 수 없다.
        if !defaults.bool(forKey: "didShowUsage") {
            DispatchQueue.main.async { self.showUsageOnce() }
        }
    }

    private func showUsageOnce() {
        defaults.set(true, forKey: "didShowUsage")
        let alert = NSAlert()
        alert.messageText = "FocusBox 사용 방법"
        alert.informativeText = usageText + "\n\n이 안내는 메뉴 막대의 FocusBox 아이콘에서 다시 볼 수 있습니다."
        alert.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func applicationWillTerminate(_ notification: Notification) {
        modifierTimer?.invalidate()
        endFocus()
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }

    private func installEscapeHandler() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            // 등록하는 단축키는 Esc뿐이라 어떤 단축키인지 가리지 않는다.
            Unmanaged<FocusBox>.fromOpaque(context).takeUnretainedValue().endFocus()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
    }

    private func addUsage(to menu: NSMenu) {
        // 비활성 메뉴 항목은 흐리게 그려지므로 직접 만든 뷰로 또렷하게 보여 준다.
        let title = NSTextField(labelWithString: "사용 방법")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let steps = NSTextField(labelWithString: usageText)
        steps.font = .menuFont(ofSize: 0)
        let size = steps.fittingSize
        let view = NSView(frame: NSRect(x: 0, y: 0, width: max(260, size.width + 28), height: size.height + 34))
        steps.frame = NSRect(x: 14, y: 6, width: size.width, height: size.height)
        title.frame = NSRect(x: 14, y: size.height + 10, width: 232, height: 18)
        view.addSubview(title)
        view.addSubview(steps)
        menu.addItem(withTitle: "사용 방법", action: nil, keyEquivalent: "").view = view
    }

    private func addDensitySlider(to menu: NSMenu) {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 46))
        let label = NSTextField(labelWithString: "블러 농도")
        label.font = .menuFont(ofSize: 0)
        label.frame = NSRect(x: 14, y: 24, width: 232, height: 18)
        let slider = NSSlider(value: blurDensity, minValue: 0, maxValue: 1,
                              target: self, action: #selector(changeDensity(_:)))
        slider.frame = NSRect(x: 48, y: 3, width: 164, height: 20)
        slider.setAccessibilityLabel("블러 농도")
        view.addSubview(label)
        view.addSubview(slider)
        for (text, x) in [("옅게", CGFloat(14)), ("짙게", 218)] {
            let end = NSTextField(labelWithString: text)
            end.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
            end.textColor = .secondaryLabelColor
            end.frame = NSRect(x: x, y: 5, width: 32, height: 16)
            view.addSubview(end)
        }
        menu.addItem(withTitle: "블러 농도", action: nil, keyEquivalent: "").view = view
    }

    @objc private func pollModifiers() {
        handleModifiers(NSEvent.modifierFlags, mouseDown: NSEvent.pressedMouseButtons != 0,
                        now: ProcessInfo.processInfo.systemUptime)
    }

    func handleModifiers(_ flags: NSEvent.ModifierFlags, mouseDown: Bool, now: TimeInterval) {
        guard flags.intersection([.control, .option, .command, .shift]) == [.control, .option, .command] else {
            modifiersSince = nil
            awaitingModifierRelease = false
            // 드래그 중에 키를 먼저 떼면 마우스를 놓을 때까지 기다린다.
            if !mouseDown { endSelection() }
            return
        }
        guard selectionPanels.isEmpty, !awaitingModifierRelease, !mouseDown else { return }
        let since = modifiersSince ?? now
        modifiersSince = since
        // 다른 앱의 ⌃⌥⌘ 조합 단축키를 누를 때 화면이 깜빡이지 않게 잠깐 기다린다.
        if now - since >= 0.15 { beginSelection() }
    }

    private func beginSelection() {
        // 어느 모니터에서든 드래그할 수 있게 화면마다 선택 막을 띄운다.
        for screen in NSScreen.screens {
            let panel = makeFocusPanel(frame: screen.frame)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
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
            let result = RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x46424F58, id: 1),
                                             GetApplicationEventTarget(), 0, &escapeKey)
            guard result == noErr, hotKeyHandler != nil else {
                NSSound.beep()
                endFocus()
                return
            }
            RegisterEventHotKey(UInt32(kVK_Escape), UInt32(controlKey | optionKey | cmdKey),
                                EventHotKeyID(signature: 0x46424F58, id: 1),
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }
}

let app = NSApplication.shared
let focusBox = FocusBox()
app.setActivationPolicy(.accessory)
app.delegate = focusBox
app.run()
