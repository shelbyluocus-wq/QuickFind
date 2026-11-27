import AppKit
import Carbon
import QuickFindCore

@MainActor
public final class HotkeyManager {
    public var onTrigger: (() -> Void)?
    public var onAccessibilityChanged: ((Bool) -> Void)?

    private let detector = DoubleTapDetector(target: .command)
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var carbonHotKeyRef: EventHotKeyRef?
    private var carbonHandlerRef: EventHandlerRef?
    private var permissionPollTimer: Timer?

    private var currentMode: HotkeyTriggerMode = .doubleCommand
    private var fallbackOptionSpace: Bool = true
    private(set) public var hasAccessibilityPermission: Bool = AXIsProcessTrusted()

    private static weak var sharedForCarbon: HotkeyManager?

    public init() {
        Self.sharedForCarbon = self
        installCarbonEventHandler()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let carbonHotKeyRef { UnregisterEventHotKey(carbonHotKeyRef) }
        if let carbonHandlerRef { RemoveEventHandler(carbonHandlerRef) }
        permissionPollTimer?.invalidate()
    }

    public func configure(mode: HotkeyTriggerMode, enableFallbackOptionSpace: Bool) {
        self.currentMode = mode
        self.fallbackOptionSpace = enableFallbackOptionSpace
        refreshAccessibilityStatus()
        teardownMonitors()
        unregisterCarbonHotKey()

        switch mode {
        case .commandSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey))
            stopPermissionPolling()

        case .optionSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
            stopPermissionPolling()

        case .commandShiftSpace:
            registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey))
            stopPermissionPolling()

        case .doubleCommand:
            detector.target = .command
            detector.reset()
            installDoubleTapMonitors()
            if enableFallbackOptionSpace {
                registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
            }
            startPermissionPollingIfNeeded()

        case .doubleOption:
            detector.target = .option
            detector.reset()
            installDoubleTapMonitors()
            if enableFallbackOptionSpace {
                registerCarbonHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
            }
            startPermissionPollingIfNeeded()
        }
    }

    public func refreshAccessibilityStatus() {
        let trusted = AXIsProcessTrusted()
        let changed = (trusted != hasAccessibilityPermission)
        hasAccessibilityPermission = trusted
        onAccessibilityChanged?(trusted)
        if changed && trusted && currentMode.requiresAccessibilityForGlobalTap {
            // Re-attach global monitor cleanly after permission is granted
            teardownMonitors()
            installDoubleTapMonitors()
            stopPermissionPolling()
        }
    }

    public func requestAccessibilityPermissionPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        startPermissionPollingIfNeeded()
    }

    public func openAccessibilitySystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionPollingIfNeeded()
    }

    // MARK: - Double-Tap Monitoring

    private func teardownMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func installDoubleTapMonitors() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.processMonitorEvent(event)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.processMonitorEvent(event)
            return event
        }
    }

    private func processMonitorEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let relevantFlags = flags.intersection([.command, .option, .control, .shift])

            let targetFlag: NSEvent.ModifierFlags = (detector.target == .command) ? .command : .option
            let targetPressed = relevantFlags.contains(targetFlag)
            let otherPressed = !relevantFlags.subtracting(targetFlag).isEmpty

            if detector.handleFlagsChanged(
                targetPressed: targetPressed,
                otherModifiersPressed: otherPressed,
                timestamp: event.timestamp
            ) {
                onTrigger?()
            }

        case .keyDown, .leftMouseDown, .rightMouseDown:
            detector.cancelDueToOtherInput()

        default:
            break
        }
    }

    // MARK: - Carbon Global Hotkey (Zero Permissions Required)

    private func installCarbonEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, _, _ in
            Task { @MainActor in
                HotkeyManager.sharedForCarbon?.onTrigger?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &carbonHandlerRef
        )
    }

    private func registerCarbonHotKey(keyCode: UInt32, modifiers: UInt32) {
        unregisterCarbonHotKey()
        let hotKeyID = EventHotKeyID(signature: OSType(0x5146_484B), id: 1) // "QFHK"
        RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &carbonHotKeyRef
        )
    }

    private func unregisterCarbonHotKey() {
        if let ref = carbonHotKeyRef {
            UnregisterEventHotKey(ref)
            carbonHotKeyRef = nil
        }
    }

    // MARK: - Permission Polling

    private func startPermissionPollingIfNeeded() {
        guard currentMode.requiresAccessibilityForGlobalTap, !AXIsProcessTrusted() else {
            stopPermissionPolling()
            return
        }
        guard permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccessibilityStatus()
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }
}
