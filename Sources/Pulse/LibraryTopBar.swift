import SwiftUI

extension View {
    /// Standard fixed header for scrolling library pages.
    func libraryScrollToolbar<Bar: View>(@ViewBuilder bar: () -> Bar) -> some View {
        safeAreaBar(edge: .top, spacing: 0) {
            bar().background(.regularMaterial)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
}

struct LibraryFindAction {
    let title: String
    let perform: () -> Void
}

private struct LibraryFindActionKey: FocusedValueKey {
    typealias Value = LibraryFindAction
}

private struct LibrarySearchActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

private struct CanRefreshHomeKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var canRefreshHome: Bool? {
        get { self[CanRefreshHomeKey.self] }
        set { self[CanRefreshHomeKey.self] = newValue }
    }

    var libraryFindAction: LibraryFindAction? {
        get { self[LibraryFindActionKey.self] }
        set { self[LibraryFindActionKey.self] = newValue }
    }

    var librarySearchAction: (() -> Void)? {
        get { self[LibrarySearchActionKey.self] }
        set { self[LibrarySearchActionKey.self] = newValue }
    }
}

struct LibrarySortMenuActions {
    let fields: [String]
    let primary: Binding<String>
    var secondary: Binding<String>? = nil
    let ascending: Binding<Bool>
    var offersDefaultOrder = false
}

private struct LibrarySortMenuKey: FocusedValueKey {
    typealias Value = LibrarySortMenuActions
}

extension FocusedValues {
    var librarySortMenu: LibrarySortMenuActions? {
        get { self[LibrarySortMenuKey.self] }
        set { self[LibrarySortMenuKey.self] = newValue }
    }
}

struct LibraryTopBar<Leading: View, Trailing: View>: View {
    var leadingInset: CGFloat = 20
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 12)
                trailing
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .background { WindowDragRegion() }
    }

    static var height: CGFloat { 52 }
}

extension LibraryTopBar where Leading == Text {
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(leading: {
            Text(title).font(MusicTypography.itemTitle).foregroundColor(.secondary)
        }, trailing: trailing)
    }
}

private struct LibraryBackActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var libraryBackAction: (() -> Void)? {
        get { self[LibraryBackActionKey.self] }
        set { self[LibraryBackActionKey.self] = newValue }
    }
}

struct LibraryBackButton: View {
    static let leadingInset: CGFloat = 8
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        LibraryToolbarButton(title: "返回", symbol: "chevron.left", action: action)
            .focusedSceneValue(\.libraryBackAction, isEnabled ? action : nil)
    }
}

struct LibraryToolbarButton: View {
    let title: String
    let symbol: String
    var size: CGFloat = 36
    var emphasized = false
    var iconSize: CGFloat? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: iconSize ?? (size == 36 ? 15 : 12), weight: .medium))
                .foregroundStyle(emphasized ? Color.pulse : Color.primary)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(LibraryToolbarIconStyle())
        .glassEffect(.regular.interactive(), in: Circle())
        .help(title)
    }
}

private struct LibraryToolbarIconStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        let highlighted = hovered && isEnabled
        configuration.label
            .scaleEffect(reduceMotion ? 1 : pressed ? 0.93 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .background {
                Circle().fill(.primary.opacity(pressed ? 0.11 : highlighted ? 0.06 : 0))
            }
            .contentShape(Circle())
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

struct LibraryToolbarMenu<Items: View>: View {
    let title: String
    let symbol: String
    var hasGlass = true
    var emphasized = false
    var emphasisColor: Color = .pulse
    var size: CGFloat = 36
    var iconSize: CGFloat? = nil
    @ViewBuilder let items: Items
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    private var symbolSize: CGFloat { iconSize ?? (size == 36 ? 15 : 12) }

    private var emphasizedImage: NSImage? {
        guard emphasized, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return nil }
        let font = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .medium)
        let palette = NSImage.SymbolConfiguration(paletteColors: [NSColor(emphasisColor)])
        guard let colored = image.withSymbolConfiguration(font.applying(palette)) else { return nil }
        colored.isTemplate = false
        return colored
    }

    var body: some View {
        Menu {
            items
        } label: {
            Label {
                Text(title)
            } icon: {
                if let emphasizedImage {
                    Image(nsImage: emphasizedImage).renderingMode(.original)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: symbolSize, weight: .medium))
                        .foregroundStyle(.primary)
                }
            }
            .labelStyle(.iconOnly)
            .frame(width: size, height: size)
            .background {
                Circle().fill(.primary.opacity(hovered && isEnabled ? 0.06 : 0))
            }
            .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(width: size, height: size)
        .tint(nil as Color?)
        .glassEffect(hasGlass ? .regular.interactive() : .identity, in: Circle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .help(title)
    }
}

struct LibraryToolbarMenuGroup<Menus: View>: View {
    @ViewBuilder let menus: Menus

    var body: some View {
        HStack(spacing: 0) {
            menus
        }
        .padding(.horizontal, 2)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

struct LibraryBrowseSearchBar: View {
    let submit: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var text = ""
    @State private var focused = false

    private var expanded: Bool { hovered || focused }

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            ZStack(alignment: .trailing) {
                searchField
                    .opacity(expanded ? 1 : 0)
                    .allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
                    .padding(.horizontal, 44)
                    .frame(maxWidth: .infinity)
                if !expanded {
                    LibraryToolbarButton(title: "搜索", symbol: "magnifyingglass") {
                        focused = true
                    }
                    .glassEffectTransition(.materialize)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 41)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onExitCommand { focused = false }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: expanded)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            NativeLibrarySearchField(prompt: "在资料库中搜索", text: $text, focused: $focused,
                                     onSubmit: {
                let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return }
                focused = false
                text = ""
                submit(query)
            }, onCancel: { focused = false })
            .frame(height: 20)
            .reservesPlaybackKeys(while: focused)
            if !text.isEmpty {
                LibraryFindClearButton {
                    text = ""
                    focused = true
                }
            }
        }
        .font(MusicTypography.body)
        .padding(.horizontal, 12)
        .frame(maxWidth: 394)
        .frame(height: 36)
        .glassEffect(expanded ? .regular.interactive() : .identity, in: Capsule())
    }
}

struct LibraryFindField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 7) {
            Button("查找", systemImage: "magnifyingglass") { focused = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .reservesPlaybackKeys()
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                LibraryFindClearButton {
                    text = ""
                    focused = true
                }
            }
        }
        .font(MusicTypography.body)
        .padding(.horizontal, 10)
        .frame(width: 210, height: 36)
        .glassEffect(.regular, in: Capsule())
        .onChange(of: isEnabled) {
            if !isEnabled { focused = false }
        }
        .focusedSceneValue(\.libraryFindAction, isEnabled ? LibraryFindAction(title: prompt) { focused = true } : nil)
    }
}

struct LibraryFindClearButton: View {
    let action: () -> Void

    var body: some View {
        Button("清除搜索", systemImage: "xmark.circle.fill", action: action)
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .help("清除搜索")
    }
}

/// Uses AppKit's field editor for mouse tracking and text selection in the title bar.
struct NativeLibrarySearchField: NSViewRepresentable {
    let prompt: String
    @Binding var text: String
    @Binding var focused: Bool
    var onSubmit: () -> Void
    var onMove: (Int) -> Bool = { _ in false }
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(prompt)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        if let editor = field.currentEditor() {
            // SwiftUI updates triggered by search suggestions must leave the
            // field editor's selection and ongoing mouse tracking intact.
            if editor.string != text {
                editor.string = text
                editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
            }
        } else if field.stringValue != text {
            field.stringValue = text
        }

        let coordinator = context.coordinator
        field.synchronizeFocus = { [weak field, weak coordinator] in
            guard let field, let coordinator, let window = field.window else { return }
            if coordinator.parent.focused {
                if field.currentEditor() == nil, window.firstResponder !== field {
                    window.makeFirstResponder(field)
                }
            } else if field.currentEditor() != nil || window.firstResponder === field {
                window.makeFirstResponder(nil)
            }
        }
        field.scheduleFocusUpdate()
    }

    final class Field: NSTextField {
        var synchronizeFocus: (() -> Void)?
        private var focusUpdateScheduled = false
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleFocusUpdate()
        }

        func scheduleFocusUpdate() {
            guard !focusUpdateScheduled else { return }
            focusUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                focusUpdateScheduled = false
                synchronizeFocus?()
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeLibrarySearchField

        init(_ parent: NativeLibrarySearchField) { self.parent = parent }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focused = true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  let editor = field.currentEditor() else { return }
            parent.text = editor.string
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.focused = false
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.moveUp(_:)):
                return parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)):
                return parent.onMove(1)
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}

struct WindowDragRegion: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .accessibilityHidden(true)
    }
}

struct MainWindowChrome: NSViewRepresentable {
    @MainActor static private(set) weak var nativeWindow: NSWindow?

    let queueExpansionRequest: Int
    let animated: Bool
    var fullScreenPlayback = false
    var onFullScreenExit: () -> Void = {}

    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.expandForQueue(request: queueExpansionRequest, animated: animated)
        view.onFullScreenExit = onFullScreenExit
        view.setFullScreenPlayback(fullScreenPlayback)
    }

    static func expandedQueueFrame(_ frame: CGRect, within screen: CGRect, maximumWidth: CGFloat) -> CGRect {
        let preferredWidth = MainPlaybackPanelLayout.windowWidthAddingPanel(to: frame.width)
        let width = min(preferredWidth, screen.width, maximumWidth)
        guard width > frame.width else { return frame }
        return CGRect(x: max(screen.minX, min(frame.minX, screen.maxX - width)),
                      y: frame.minY, width: width, height: frame.height)
    }

    final class ChromeView: NSView {
        private var lastRequest = 0
        private var expandedWidth: CGFloat?
        private var isExpanding = false
        private var fullScreenPlayback = false
        private var ownsFullScreen = false
        private var enteringFullScreen = false
        var onFullScreenExit: () -> Void = {}

        func setFullScreenPlayback(_ requested: Bool) {
            guard fullScreenPlayback != requested else { return }
            fullScreenPlayback = requested
            scheduleFullScreenUpdate()
        }

        private func scheduleFullScreenUpdate() {
            DispatchQueue.main.async { [weak self] in self?.updateFullScreen() }
        }

        private func updateFullScreen() {
            guard let window, !enteringFullScreen else { return }
            let isFullScreen = window.styleMask.contains(.fullScreen)
            if fullScreenPlayback, !isFullScreen {
                guard window.isVisible, !window.isMiniaturized else { return }
                ownsFullScreen = true
                enteringFullScreen = true
                window.toggleFullScreen(nil)
            } else if !fullScreenPlayback, ownsFullScreen {
                ownsFullScreen = false
                if isFullScreen { window.toggleFullScreen(nil) }
            }
        }

        @objc private func didEnterFullScreen() {
            enteringFullScreen = false
            if ownsFullScreen { scheduleFullScreenUpdate() }
        }

        @objc private func didExitFullScreen() {
            enteringFullScreen = false
            ownsFullScreen = false
            if fullScreenPlayback { onFullScreenExit() }
        }

        @objc private func didBecomeReadyForFullScreen() {
            if fullScreenPlayback { scheduleFullScreenUpdate() }
        }

        func expandForQueue(request: Int, animated: Bool) {
            guard request != lastRequest, let window else { return }
            lastRequest = request
            guard !isExpanding, !window.isZoomed, !window.styleMask.contains(.fullScreen),
                  let screen = window.screen?.visibleFrame else { return }
            let frame = window.frame
            if let expandedWidth, abs(frame.width - expandedWidth) < 1 { return }
            let target = MainWindowChrome.expandedQueueFrame(frame, within: screen, maximumWidth: window.maxSize.width)
            guard target != frame else { return }
            expandedWidth = target.width
            if animated && window.isVisible {
                isExpanding = true
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.32
                    window.animator().setFrame(target, display: true)
                } completionHandler: { [weak self] in
                    Task { @MainActor in self?.isExpanding = false }
                }
            } else {
                window.setFrame(target, display: true)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            notifications.removeObserver(self)
            guard let window else { return }
            MainWindowChrome.nativeWindow = window
            notifications.addObserver(self, selector: #selector(didEnterFullScreen),
                                      name: NSWindow.didEnterFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(didExitFullScreen),
                                      name: NSWindow.didExitFullScreenNotification, object: window)
            notifications.addObserver(self, selector: #selector(didBecomeReadyForFullScreen),
                                      name: NSWindow.didBecomeKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(didBecomeReadyForFullScreen),
                                      name: NSWindow.didDeminiaturizeNotification, object: window)
            if fullScreenPlayback { scheduleFullScreenUpdate() }
            // A native toolbar covers mouse events in the SwiftUI top bar even when empty.
            window.isMovableByWindowBackground = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }
    }
}

enum MainPlaybackPanelLayout {
    static let separatorWidth: CGFloat = 1
    static let maximumWidth: CGFloat = 258
    private static let minimumWidth: CGFloat = 210
    private static let widthFraction: CGFloat = 0.215

    static func width(windowWidth: CGFloat) -> CGFloat {
        min(maximumWidth, max(minimumWidth, windowWidth * widthFraction))
    }

    static func windowWidthAddingPanel(to contentWidth: CGFloat) -> CGFloat {
        let base = contentWidth + separatorWidth
        let proportional = base / (1 - widthFraction)
        return min(base + maximumWidth, max(base + minimumWidth, proportional))
    }
}

struct LibraryNameSortMenu: View {
    @Binding var ascending: Bool

    var body: some View {
        LibraryToolbarMenu(title: "排序选项", symbol: "line.3.horizontal.decrease") {
            Picker("按名称排序", selection: $ascending) {
                Text("升序").tag(true)
                Text("降序").tag(false)
            }
            .pickerStyle(.inline)
        }
    }
}

struct LibraryStatusSummary: View {
    let countLabel: String
    let seconds: Int
    var bytes: Int64? = nil
    @AppStorage("trackStatusShowsExactTime") private var showsExactTime = false

    var body: some View {
        if seconds > 0 {
            Button { showsExactTime.toggle() } label: { summary }
                .buttonStyle(.plain)
        } else {
            summary
        }
    }

    private var summary: some View {
        var parts = [countLabel]
        if seconds > 0 {
            let time = Duration.seconds(seconds).formatted(
                .units(allowed: [.days, .hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1)
                    .locale(Locale(identifier: "zh_CN"))
            )
            parts.append(showsExactTime ? exactStatusTime(seconds) + "（总时间）" : time)
        }
        if let bytes {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return Text(parts.joined(separator: "，"))
            .font(MusicTypography.metadata)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func exactStatusTime(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        let remainder = seconds % 60
        if hours >= 24 {
            return String(format: "%lld:%02lld:%02lld:%02lld", hours / 24, hours % 24, minutes, remainder)
        }
        if hours > 0 { return String(format: "%lld:%02lld:%02lld", hours, minutes, remainder) }
        return String(format: "%lld:%02lld", minutes, remainder)
    }
}
