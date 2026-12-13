import AppKit
import SwiftUI

struct TrackTableBottomInset: NSViewRepresentable {
    struct Reveal {
        let id: UUID
        let row: Int
        let rowCount: Int
        var takesKeyboardFocus = false
        var isCurrent: () -> Bool = { true }
        let complete: () -> Void
    }

    let bottom: CGFloat
    var keepsHeaderVisible = false
    var songColumnWidths: Binding<Data>?
    var loadMore: (() -> Void)? = nil
    var reveal: Reveal? = nil
    var usesFixedRowHeight = false

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.bottom = bottom
        view.keepsHeaderVisible = keepsHeaderVisible
        view.songColumnWidths = songColumnWidths
        view.loadMore = loadMore
        view.reveal = reveal
        view.usesFixedRowHeight = usesFixedRowHeight
        view.schedule()
    }

    final class Anchor: NSView {
        var bottom: CGFloat = 0
        var keepsHeaderVisible = false
        var loadMore: (() -> Void)?
        var reveal: Reveal?
        var usesFixedRowHeight = false
        private weak var fixedHeightTable: NSTableView?
        private var scrolledReveal: UUID?
        var songColumnWidths: Binding<Data>?
        private weak var sizedTable: NSTableView?
        private var defaultWidths: [String: CGFloat] = [:]
        private var appliedWidths: Data?
        private weak var observedClip: NSClipView?
        private var scrollObserver: NSObjectProtocol?
        private var updateScheduled = false
        private var active = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
        }

        override func layout() {
            super.layout()
            schedule()
        }

        func schedule() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                self.apply()
            }
        }

        private func apply() {
            guard active, window != nil, !bounds.isEmpty, let scroll = matchingScrollView(),
                  let table = scroll.documentView as? NSTableView else { return }
            if usesFixedRowHeight && table.usesAutomaticRowHeights {
                table.usesAutomaticRowHeights = false
                fixedHeightTable = table
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
            } else if !usesFixedRowHeight && fixedHeightTable === table {
                fixedHeightTable = nil
                table.usesAutomaticRowHeights = true
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
            }
            if keepsHeaderVisible {
                applySongColumnDefaults(to: table)
                if let header = table.headerView, header.frame.height > 21 {
                    header.setFrameSize(NSSize(width: header.frame.width, height: 21))
                    scroll.tile()
                }
            }
            applyHeaderCells(to: table)
            var insets = scroll.contentInsets
            let top = keepsHeaderVisible ? max(0, scroll.convert(scroll.bounds, to: nil).maxY - convert(bounds, to: nil).maxY) : 0
            let headerHeight = table.headerView?.frame.height ?? 0
            let lastRowBottom = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
            // Short lists already end above the player. Keep the native empty-row stripes visible there.
            let needsBottomInset = lastRowBottom > max(0, bounds.height - headerHeight - bottom)
            let desiredBottom = needsBottomInset ? max(insets.bottom, bottom)
                : (insets.bottom == bottom ? 0 : insets.bottom)
            if insets.bottom != desiredBottom || insets.top < top {
                insets.bottom = desiredBottom
                insets.top = max(insets.top, top)
                scroll.automaticallyAdjustsContentInsets = false
                scroll.contentInsets = insets
            }
            observeScroll(loadMore == nil ? nil : scroll.contentView)
            if let reveal, reveal.id != scrolledReveal, table.numberOfRows == reveal.rowCount, reveal.isCurrent() {
                scrolledReveal = reveal.id
                if table.selectedRow != reveal.row {
                    table.selectRowIndexes(IndexSet(integer: reveal.row), byExtendingSelection: false)
                }
                let clip = scroll.contentView
                let target = table.rect(ofRow: reveal.row)
                var visible = table.visibleRect
                if needsBottomInset {
                    visible.size.height = max(0, visible.height - bottom)
                }
                if target.minY < visible.minY || target.maxY > visible.maxY {
                    var proposedBounds = clip.bounds
                    proposedBounds.origin.y = target.midY - visible.height / 2
                    let constrainedY = clip.constrainBoundsRect(proposedBounds).minY
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: constrainedY))
                    scroll.reflectScrolledClipView(clip)
                }
                if reveal.takesKeyboardFocus {
                    table.window?.makeFirstResponder(table)
                }
                reveal.complete()
            }
            if let loadMore {
                let visibleRows = table.rows(in: scroll.documentVisibleRect)
                if visibleRows.length > 0, NSMaxRange(visibleRows) >= table.numberOfRows - 10 {
                    loadMore()
                }
            }
        }

        private func applySongColumnDefaults(to table: NSTableView) {
            if table.columnAutoresizingStyle != .noColumnAutoresizing {
                table.columnAutoresizingStyle = .noColumnAutoresizing
            }
            if sizedTable !== table {
                NotificationCenter.default.removeObserver(self, name: NSTableView.columnDidResizeNotification,
                                                          object: sizedTable)
                sizedTable = table
                appliedWidths = nil
                let calibrated: [String: CGFloat] = [
                    "标题": 175, "时长": 42, "艺人": 108, "专辑": 108, "类型": 64, "播放次数": 75
                ]
                defaultWidths = Dictionary(table.tableColumns.map { ($0.title, calibrated[$0.title] ?? $0.width) },
                                           uniquingKeysWith: { first, _ in first })
                NotificationCenter.default.addObserver(self, selector: #selector(columnDidResize(_:)),
                                                       name: NSTableView.columnDidResizeNotification, object: table)
            }
            let data = songColumnWidths?.wrappedValue ?? Data()
            guard appliedWidths != data else { return }
            appliedWidths = data
            let stored = (try? JSONDecoder().decode([String: CGFloat].self, from: data)) ?? [:]
            for column in table.tableColumns {
                if let width = stored[column.title] ?? defaultWidths[column.title], width.isFinite {
                    let clamped = min(column.maxWidth, max(column.minWidth, width))
                    if column.width != clamped { column.width = clamped }
                }
            }
        }

        @objc private func columnDidResize(_ notification: Notification) {
            guard active, let binding = songColumnWidths, let table = sizedTable, let header = table.headerView,
                  let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, !column.title.isEmpty else { return }
            let event = NSApp.currentEvent
            let pointerInHeader = event.map { event in
                (event.type == .leftMouseUp || event.type == .leftMouseDragged) &&
                    event.window === header.window &&
                    header.bounds.contains(header.convert(event.locationInWindow, from: nil))
            } ?? false
            guard header.resizedColumn >= 0 || pointerInHeader else { return }
            var widths = (try? JSONDecoder().decode([String: CGFloat].self, from: binding.wrappedValue)) ?? [:]
            widths[column.title] = column.width
            if let data = try? JSONEncoder().encode(widths) {
                appliedWidths = data
                binding.wrappedValue = data
            }
        }

        private func applyHeaderCells(to table: NSTableView) {
            for column in table.tableColumns {
                if keepsHeaderVisible, column.title == "时长", !(column.headerCell is DurationHeaderCell) {
                    let cell = DurationHeaderCell(textCell: column.title)
                    cell.font = .systemFont(ofSize: 13, weight: .medium)
                    cell.textColor = column.headerCell.textColor
                    cell.alignment = .right
                    column.headerCell = cell
                    table.headerView?.needsDisplay = true
                    continue
                }
                let symbol: String
                let label: String
                switch column.title {
                case "☁":
                    symbol = "cloud"
                    label = "下载状态"
                case "☆":
                    symbol = "star"
                    label = "喜爱"
                default:
                    continue
                }
                guard !(column.headerCell is StatusHeaderCell) else { continue }
                let cell = StatusHeaderCell(textCell: column.title)
                cell.symbol = symbol
                cell.setAccessibilityLabel(label)
                column.headerCell = cell
                table.headerView?.needsDisplay = true
            }
        }

        private func observeScroll(_ clip: NSClipView?) {
            guard observedClip !== clip || (clip == nil && scrollObserver != nil) else { return }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            scrollObserver = nil
            observedClip = clip
            guard let clip else { return }
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule() }
            }
        }

        // SwiftUI hosts the native table beside this anchor in the same subtree.
        private func matchingScrollView() -> NSScrollView? {
            let area = convert(bounds, to: nil)
            var container = superview
            while let candidate = container {
                if let match = findTable(in: candidate, overlapping: area) { return match }
                container = candidate.superview
            }
            return nil
        }

        private func findTable(in view: NSView, overlapping area: CGRect) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView {
                let overlap = scroll.convert(scroll.bounds, to: nil).intersection(area)
                if overlap.width > area.width / 2 && overlap.height > area.height / 2 {
                    return scroll
                }
            }
            return view.subviews.lazy.compactMap { self.findTable(in: $0, overlapping: area) }.first
        }

        func invalidate() {
            // Retiling a table while SwiftUI dismantles its rows can re-enter their layout.
            active = false
            NotificationCenter.default.removeObserver(self, name: NSTableView.columnDidResizeNotification, object: sizedTable)
            observeScroll(nil)
        }
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.invalidate() }
}

private final class DurationHeaderCell: NSTableHeaderCell {
    override var alignment: NSTextAlignment {
        get { super.alignment }
        set { super.alignment = .right }
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame.offsetBy(dx: 6, dy: 1), in: controlView)
    }
}

private final class StatusHeaderCell: NSTableHeaderCell {
    var symbol = ""

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let style = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            .applying(.init(paletteColors: [.labelColor]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(style) else { return }
        let origin = NSPoint(x: floor(cellFrame.midX - image.size.width / 2),
                             y: floor(cellFrame.midY - image.size.height / 2))
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero,
                   operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
