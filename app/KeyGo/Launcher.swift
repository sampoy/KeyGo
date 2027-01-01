import AppKit
import Carbon
import QuartzCore

struct LauncherSearchOutcome {
    let matches: [Configuration.Match]?
    let searchingFolders: Bool
}

final class LauncherPanel: NSPanel, NSWindowDelegate {
    var onSubmit: ((Configuration.Match, String) -> Void)?
    var matches: ((String, UUID?) -> LauncherSearchOutcome)?
    var onPresent: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onSettings: (() -> Void)?
    private var searchingApps = false
    private var searchingFolders = false
    private var results: [Configuration.Match] = []
    private var selection = 0
    private var firstVisible = 0
    private var lastInputText = ""
    private var userMovedSelection = false
    private var preferred: UUID?
    private let choices = NSStackView()
    private let rowHeight: CGFloat = 34
    private let maximumRows = 5
    private let compactHeight: CGFloat = 122
    private let input = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    private let editor = LauncherFieldEditor()
    private var outsideMonitor: Any?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 122),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        delegate = self

        let surface = NSView()
        let gradient = CAGradientLayer()
        gradient.colors = [
            NSColor(srgbRed: 0.94, green: 0.92, blue: 0.99, alpha: 1).cgColor,
            NSColor(srgbRed: 0.99, green: 0.98, blue: 0.97, alpha: 1).cgColor
        ]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.cornerRadius = 20
        gradient.borderWidth = 1
        gradient.borderColor = NSColor(srgbRed: 0.31, green: 0.24, blue: 0.67, alpha: 0.14).cgColor
        gradient.masksToBounds = true
        surface.layer = gradient
        surface.wantsLayer = true
        contentView = surface

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)

        let inputFont = NSFont.systemFont(ofSize: 27)
        input.placeholderAttributedString = NSAttributedString(
            string: "输入指令、应用、文件夹或搜索词",
            attributes: [
                .font: inputFont,
                .foregroundColor: NSColor(srgbRed: 0.35, green: 0.33, blue: 0.41, alpha: 1)
            ]
        )
        input.setAccessibilityLabel("指令或搜索关键词")
        input.font = inputFont
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.cell?.wraps = false
        input.cell?.isScrollable = true
        input.lineBreakMode = .byClipping
        input.target = self
        input.action = #selector(submit)
        input.delegate = self

        let settingsLabel = "打开 KeyGo 设置"
        let settings = NSButton(
            image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: settingsLabel) ?? NSImage(),
            target: self, action: #selector(openSettings)
        )
        settings.isBordered = false
        settings.imageScaling = .scaleNone
        settings.contentTintColor = .labelColor
        settings.toolTip = settingsLabel
        settings.setAccessibilityLabel(settingsLabel)

        hint.font = .systemFont(ofSize: 15)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        let keys = NSStackView(views: [
            Self.keyHint("Esc", action: "关闭"), Self.keyHint("↵", action: "执行")
        ])
        keys.spacing = 13
        keys.setContentCompressionResistancePriority(.required, for: .horizontal)
        let divider = NSBox()
        divider.boxType = .separator

        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 0
        choices.setAccessibilityLabel("候选结果")
        choices.isHidden = true

        for view in [icon, input, settings, divider, choices, hint, keys] {
            surface.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 17),
            icon.centerYAnchor.constraint(equalTo: input.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 46),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            input.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            input.trailingAnchor.constraint(equalTo: settings.leadingAnchor, constant: -8),
            input.topAnchor.constraint(equalTo: surface.topAnchor, constant: 19),
            settings.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            settings.centerYAnchor.constraint(equalTo: input.centerYAnchor),
            settings.widthAnchor.constraint(equalToConstant: 34),
            settings.heightAnchor.constraint(equalTo: settings.widthAnchor),
            divider.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 18),
            divider.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            divider.topAnchor.constraint(equalTo: surface.topAnchor, constant: 72),
            choices.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 5),
            choices.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            choices.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
            hint.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 22),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -16),
            keys.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20),
            keys.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
            keys.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -13)
        ])

        editor.isFieldEditor = true
        editor.onEscape = { [weak self] in self?.dismiss() }
        editor.onReturn = { [weak self] in self?.submit() }
        editor.moveSelection = { [weak self] offset in self?.moveSelection(by: offset) ?? false }
    }

    private static func keyHint(_ key: String, action: String) -> NSStackView {
        let label = NSTextField(labelWithString: key)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        let cap = NSBox()
        cap.boxType = .custom
        cap.cornerRadius = 5
        cap.borderWidth = 1
        cap.borderColor = NSColor(srgbRed: 0.82, green: 0.80, blue: 0.86, alpha: 1)
        cap.fillColor = .white
        cap.contentViewMargins = .zero
        cap.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cap.widthAnchor.constraint(equalToConstant: key == "Esc" ? 32 : 23),
            cap.heightAnchor.constraint(equalToConstant: 22),
            label.centerXAnchor.constraint(equalTo: cap.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: cap.centerYAnchor)
        ])
        let title = NSTextField(labelWithString: action)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let pair = NSStackView(views: [cap, title])
        pair.spacing = 5
        return pair
    }

    override var canBecomeKey: Bool { true }

    func present(language: LauncherInputLanguage, prefill: String = "", preferred: UUID? = nil) {
        onPresent?()
        self.preferred = preferred
        selection = 0
        firstVisible = 0
        lastInputText = prefill
        userMovedSelection = false
        searchingApps = false
        searchingFolders = false
        results = []
        if !isVisible, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            setFrame(NSRect(x: area.midX - frame.width / 2, y: area.midY - compactHeight / 2,
                            width: frame.width, height: compactHeight), display: false)
        }
        let fadeIn = !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if fadeIn { alphaValue = 0 }
        input.stringValue = prefill
        makeKeyAndOrderFront(nil)
        if fadeIn {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        }
        makeFirstResponder(input)
        if let fieldEditor = input.currentEditor() {
            fieldEditor.selectedRange = NSRange(location: (prefill as NSString).length, length: 0)
            if let context = fieldEditor.inputContext {
                selectInputLanguage(language, in: context)
            }
        }
        updateHint()
        if outsideMonitor == nil {
            outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.frame.contains(NSEvent.mouseLocation) else { return }
                    self.dismiss()
                }
            }
        }
    }

    private func selectInputLanguage(_ language: LauncherInputLanguage, in context: NSTextInputContext) {
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true
        ] as [String: Any]
        guard let sources = TISCreateInputSourceList(filter as CFDictionary, false)?
            .takeRetainedValue() as? [TISInputSource] else { return }
        let matchingIDs = sources.compactMap { source -> String? in
            guard let languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
                  let identifier = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
            let codes = Unmanaged<CFArray>.fromOpaque(languages).takeUnretainedValue() as? [String] ?? []
            guard codes.contains(where: { $0 == language.rawValue || $0.hasPrefix(language.rawValue + "-") }) else {
                return nil
            }
            if language == .english {
                guard let ascii = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable),
                      CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(ascii).takeUnretainedValue()) else {
                    return nil
                }
            }
            return Unmanaged<CFString>.fromOpaque(identifier).takeUnretainedValue() as String
        }
        if let current = context.selectedKeyboardInputSource, matchingIDs.contains(current) { return }
        if let identifier = matchingIDs.first {
            context.selectedKeyboardInputSource = identifier
        } else if language == .english,
                  let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let identifier = TISGetInputSourceProperty(layout, kTISPropertyInputSourceID) {
            context.selectedKeyboardInputSource = Unmanaged<CFString>.fromOpaque(identifier).takeUnretainedValue() as String
        }
    }

    func dismiss() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        searchingApps = false
        searchingFolders = false
        userMovedSelection = false
        onDismiss?()
        if isVisible { orderOut(nil) }
        alphaValue = 1
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        (client as? NSTextField) === input ? editor : nil
    }

    func showError(_ error: String) {
        hint.stringValue = error
        hint.toolTip = error
        hint.textColor = .systemRed
    }

    @objc private func submit() {
        guard !editor.hasMarkedText(), !editor.isHandlingMarkedKey, !searchingApps else { return }
        if results.indices.contains(selection) {
            onSubmit?(results[selection], input.currentEditor()?.string ?? input.stringValue)
        } else if !(input.currentEditor()?.string ?? input.stringValue).trimmed.isEmpty {
            showError("未找到匹配项。")
        }
    }

    @objc private func choose(_ sender: NSButton) {
        selection = sender.tag
        submit()
    }

    @objc private func openSettings() {
        onSettings?()
    }

    private func moveSelection(by offset: Int) -> Bool {
        guard results.count > 1 else { return false }
        userMovedSelection = true
        selection = min(max(selection + offset, 0), results.count - 1)
        renderResults()
        return true
    }

    func refreshResults() {
        if isVisible { updateHint() }
    }

    private func updateHint() {
        let text = input.currentEditor()?.string ?? input.stringValue
        if text != lastInputText {
            lastInputText = text
            userMovedSelection = false
        }
        let outcome = matches?(text, preferred) ?? LauncherSearchOutcome(matches: [], searchingFolders: false)
        searchingApps = outcome.matches == nil && !text.trimmed.isEmpty
        searchingFolders = outcome.searchingFolders && !text.trimmed.isEmpty
        let updated = outcome.matches ?? []
        let previousSelectedID = results.indices.contains(selection) ? results[selection].item.id : nil
        if results.map(\.item.id) != updated.map(\.item.id) {
            if userMovedSelection,
               let previousSelectedID,
               let preservedIndex = updated.firstIndex(where: { $0.item.id == previousSelectedID }) {
                selection = preservedIndex
            } else {
                selection = 0
                firstVisible = 0
            }
        }
        results = updated
        renderResults()
        if text.trimmed.isEmpty {
            hint.stringValue = ""
        }
    }

    private static let rowIcons: [ActionKind: NSImage] = {
        let tint = NSColor(srgbRed: 0.31, green: 0.24, blue: 0.67, alpha: 0.85)
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let mapping: [(ActionKind, String)] = [
            (.app, "square.grid.2x2"),
            (.folder, "folder.fill"),
            (.web, "globe"),
            (.search, "magnifyingglass")
        ]
        var icons: [ActionKind: NSImage] = [:]
        for (kind, symbolName) in mapping {
            guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { continue }
            let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            icons[kind] = tinted
        }
        return icons
    }()

    private func rowTitle(for match: Configuration.Match, selected: Bool) -> (attributed: NSAttributedString, plain: String) {
        let item = match.item
        let destination = switch item.kind {
        case .app: match.location ?? "应用"
        case .folder: match.location ?? "文件夹"
        case .web, .search:
            URL(string: match.query == nil && item.kind == .search ? item.homeURL : item.target)?.host ?? "网页"
        }
        let action = match.query.map { "在\(item.name)搜索“\($0)”" } ?? "打开 \(item.name)"
        let plain = "\(action)    ·    \(destination)"

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let primaryFont = NSFont.systemFont(ofSize: 14, weight: selected ? .semibold : .regular)
        let secondaryFont = NSFont.systemFont(ofSize: 13, weight: .regular)
        let primaryAttributes: [NSAttributedString.Key: Any] = [
            .font: primaryFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let secondaryAttributes: [NSAttributedString.Key: Any] = [
            .font: secondaryFont,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]

        let attributed = NSMutableAttributedString(string: "  ", attributes: primaryAttributes)
        if let icon = Self.rowIcons[item.kind] {
            let attachment = NSTextAttachment()
            attachment.image = icon
            attachment.bounds = CGRect(x: 0, y: -2.5, width: icon.size.width, height: icon.size.height)
            attributed.append(NSAttributedString(attachment: attachment))
            attributed.append(NSAttributedString(string: "  ", attributes: primaryAttributes))
        }
        attributed.append(NSAttributedString(string: action, attributes: primaryAttributes))
        attributed.append(NSAttributedString(string: "   ·   \(destination)", attributes: secondaryAttributes))
        return (attributed, plain)
    }

    private func renderResults() {
        for view in choices.arrangedSubviews {
            choices.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let count = min(maximumRows, results.count)
        choices.isHidden = count == 0
        if count > 0 {
            firstVisible = min(firstVisible, selection)
            firstVisible = max(firstVisible, selection - count + 1)
            for index in firstVisible ..< (firstVisible + count) {
                let match = results[index]
                let selected = index == selection
                let row = rowTitle(for: match, selected: selected)
                let button = NSButton(title: row.plain, target: self, action: #selector(choose(_:)))
                button.attributedTitle = row.attributed
                button.toolTip = row.plain
                button.tag = index
                button.isBordered = false
                button.alignment = .left
                button.cell?.lineBreakMode = .byTruncatingTail
                button.setAccessibilityValue(selected ? "已选中" : "")
                button.wantsLayer = true
                button.layer?.cornerRadius = 7
                if selected {
                    button.layer?.backgroundColor = NSColor(srgbRed: 0.85, green: 0.81, blue: 0.96, alpha: 1).cgColor
                }
                choices.addArrangedSubview(button)
                button.translatesAutoresizingMaskIntoConstraints = false
                button.widthAnchor.constraint(equalTo: choices.widthAnchor).isActive = true
                button.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            }
        }

        let height = compactHeight + CGFloat(count) * rowHeight
        if height != frame.height {
            setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height), display: true)
        }
        hint.textColor = .secondaryLabelColor
        if results.count > 1 {
            let suffix = searchingFolders ? "   ·   正在查找文件夹…" : ""
            hint.stringValue = "↑ ↓ 选择   \(selection + 1) / \(results.count)\(suffix)"
        } else if searchingApps {
            hint.stringValue = "正在查找应用…"
        } else if searchingFolders {
            hint.stringValue = "正在查找文件夹…"
        } else {
            hint.stringValue = ""
        }
        hint.toolTip = hint.stringValue.isEmpty ? nil : hint.stringValue
    }
}

extension LauncherPanel: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { updateHint() }
}

private final class LauncherFieldEditor: NSTextView {
    var onEscape: (() -> Void)?
    var onReturn: (() -> Void)?
    var moveSelection: ((Int) -> Bool)?
    private(set) var isHandlingMarkedKey = false

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            switch event.keyCode {
            case 53:
                onEscape?()
                return
            case 125, 126:
                let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
                if modifiers.isEmpty, moveSelection?(event.keyCode == 125 ? 1 : -1) == true { return }
            case 36, 76:
                if !event.isARepeat { onReturn?() }
                return
            default:
                break
            }
        }
        isHandlingMarkedKey = hasMarkedText()
        defer { isHandlingMarkedKey = false }
        super.keyDown(with: event)
    }
}
