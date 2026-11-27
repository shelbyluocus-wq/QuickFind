import AppKit
import SwiftUI
import QuickLookUI

// MARK: - Translucent Native Glass Background

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

// MARK: - Native Quick Look Preview Pane

struct QuickLookPreviewView: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.shouldCloseWithWindow = false
        if let url {
            view.previewItem = url as NSURL
        }
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        let currentURL = (nsView.previewItem as? NSURL) as URL?
        if currentURL != url {
            nsView.previewItem = url as NSURL?
        }
    }
}

// MARK: - Keyboard-First Native Search Field (IME-Safe)

struct SearchKeyCallbacks {
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void
    var onReturn: (Bool) -> Void // Bool = commandPressed
    var onEscape: () -> Void
    var onTogglePreview: () -> Void
    var onToggleActionMenu: () -> Void
    var onCloseActionMenu: () -> Void
    var onCopyPath: () -> Void
    var onCopyFile: () -> Void
    var onOpenInTerminal: () -> Void
    var onMoveToTrash: () -> Void
    var onSelectCategoryDigit: (Int) -> Void
    var onSpacePreviewWhenEmpty: () -> Void
    var isActionMenuOpen: () -> Bool
    var hasResults: () -> Bool
}

struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusToken: Int
    var callbacks: SearchKeyCallbacks

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> KeyHandlingTextField {
        let field = KeyHandlingTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 22, weight: .regular)
        field.textColor = NSColor.labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.keyInterceptor = { [weak coordinator = context.coordinator] event in
            coordinator?.handleSpecialKeyEvent(event) ?? false
        }
        return field
    }

    func updateNSView(_ nsView: KeyHandlingTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                guard let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                if let editor = window.fieldEditor(false, for: nsView) as? NSTextView {
                    editor.selectAll(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeSearchField
        var lastFocusToken: Int = -1

        init(parent: NativeSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let raw = field.stringValue
            let sanitized = raw.replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            if sanitized != raw {
                field.stringValue = sanitized
            }
            if parent.text != sanitized {
                parent.text = sanitized
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Never intercept navigation or confirmation keys while Chinese/Japanese IME is composing!
            if textView.hasMarkedText() {
                return false
            }

            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                parent.callbacks.onMoveUp()
                return true

            case #selector(NSResponder.moveDown(_:)):
                parent.callbacks.onMoveDown()
                return true

            case #selector(NSResponder.insertNewline(_:)):
                let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
                parent.callbacks.onReturn(flags.contains(.command))
                return true

            case #selector(NSResponder.cancelOperation(_:)):
                parent.callbacks.onEscape()
                return true

            case #selector(NSResponder.insertTab(_:)):
                if parent.callbacks.hasResults() {
                    parent.callbacks.onTogglePreview()
                    return true
                }
                return false

            case #selector(NSResponder.moveRight(_:)):
                // Listary signature: Right Arrow at end of text opens Action Drawer
                let sel = textView.selectedRange()
                let len = (textView.string as NSString).length
                if sel.length == 0 && sel.location == len && parent.callbacks.hasResults() && !parent.callbacks.isActionMenuOpen() {
                    parent.callbacks.onToggleActionMenu()
                    return true
                }
                return false

            case #selector(NSResponder.moveLeft(_:)):
                if parent.callbacks.isActionMenuOpen() {
                    parent.callbacks.onCloseActionMenu()
                    return true
                }
                return false

            default:
                return false
            }
        }

        func handleSpecialKeyEvent(_ event: NSEvent) -> Bool {
            // Respect active IME marked text
            if let window = event.window,
               let textView = window.firstResponder as? NSTextView,
               textView.hasMarkedText() {
                return false
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let keyCode = event.keyCode
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Shift + Space -> Toggle Quick Look Preview anytime
            if keyCode == 49 && flags == .shift {
                parent.callbacks.onTogglePreview()
                return true
            }

            // Space when search bar is empty -> Quick Look Preview selected recent item
            if keyCode == 49 && flags.isEmpty && parent.text.isEmpty && parent.callbacks.hasResults() {
                parent.callbacks.onSpacePreviewWhenEmpty()
                return true
            }

            // Cmd + Return -> Reveal in Finder
            if (keyCode == 36 || keyCode == 76) && flags.contains(.command) {
                parent.callbacks.onReturn(true)
                return true
            }

            // Cmd + Y -> Toggle Quick Look Preview (Finder convention)
            if flags == .command && chars == "y" {
                parent.callbacks.onTogglePreview()
                return true
            }

            // Cmd + K -> Toggle Action Menu (Listary / Raycast convention)
            if flags == .command && chars == "k" {
                parent.callbacks.onToggleActionMenu()
                return true
            }

            // Cmd + Shift + C -> Copy full path
            if flags == [.command, .shift] && chars == "c" {
                parent.callbacks.onCopyPath()
                return true
            }

            // Option + Cmd + C -> Copy actual file object
            if flags == [.command, .option] && chars == "c" {
                parent.callbacks.onCopyFile()
                return true
            }

            // Cmd + C when NO text is selected in search field -> Copy full path of selected result
            if flags == .command && chars == "c" {
                if let window = event.window,
                   let textView = window.firstResponder as? NSTextView,
                   textView.selectedRange().length == 0,
                   parent.callbacks.hasResults() {
                    parent.callbacks.onCopyPath()
                    return true
                }
                return false
            }

            // Cmd + T -> Open containing folder in Terminal
            if flags == .command && chars == "t" {
                parent.callbacks.onOpenInTerminal()
                return true
            }

            // Cmd + Backspace -> Move to Trash
            if flags == .command && keyCode == 51 && parent.callbacks.hasResults() {
                parent.callbacks.onMoveToTrash()
                return true
            }

            // Cmd + 1..6 -> Switch Category Filter
            if flags == .command, let digit = Int(chars), (1...6).contains(digit) {
                parent.callbacks.onSelectCategoryDigit(digit)
                return true
            }

            return false
        }
    }
}

final class KeyHandlingTextField: NSTextField {
    var keyInterceptor: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let keyInterceptor, keyInterceptor(event) {
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            switch chars {
            case "v":
                return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x":
                return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "a":
                return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "c":
                return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "z":
                return NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
            default:
                break
            }
        } else if flags == [.command, .shift], chars == "z" {
            return NSApp.sendAction(Selector(("redo:")), to: nil, from: self)
        }
        return super.performKeyEquivalent(with: event)
    }
}
