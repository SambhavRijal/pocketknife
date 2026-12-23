import AppKit
import SwiftUI
import PocketknifeKit

/// The Cleaner utility: measured categories with checkboxes and expandable top items,
/// the Trash, a "Clean" button that moves the selection to the Trash, and the weekly reminder.
struct CleanerPanel: View {
    private let cleaner = DiskCleaner.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CleanerHeaderCard()

            if let report = cleaner.lastReport {
                CleanupSummaryCard(
                    title: report.movedCount > 0
                        ? "Moved \(CleanupFS.format(report.movedBytes)) to the Trash"
                        : "Nothing was moved",
                    detail: report.movedCount > 0
                        ? "\(report.movedCount) item\(report.movedCount == 1 ? "" : "s"). Empty the Trash below to free the space."
                        : "See below for why.",
                    failures: report.failures,
                    onDismiss: { cleaner.lastReport = nil }
                )
            }

            if !cleaner.categories.isEmpty {
                CleanerCategoriesCard()
            } else if cleaner.isScanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Measuring…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .panelCard()
            }

            CleanerTrashCard()
            CleanerReminderCard()
        }
        .onAppear { cleaner.scanIfNeeded() }
    }
}

// MARK: - Header

private struct CleanerHeaderCard: View {
    private let cleaner = DiskCleaner.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 10) {
                    CleanupIconTile(symbol: "sparkles", colors: [.teal, .blue])
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Cleaner")
                            .font(.system(size: 13, weight: .semibold))
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button {
                        cleaner.scan()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(cleaner.isScanning || cleaner.isCleaning)
                    .help("Scan again")
                }

                if cleaner.isScanning {
                    PKMeter(fraction: cleaner.scanProgress, color: .teal)
                }
            }
            PKDivider()
            PKCardSection {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Selected")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(CleanupFS.format(cleaner.selectedBytes))
                            .font(.system(size: 20, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.teal)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Found")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(CleanupFS.format(cleaner.totalBytes))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                    }
                }
                PKMeter(fraction: cleaner.totalBytes > 0 ? Double(cleaner.selectedBytes) / Double(cleaner.totalBytes) : 0,
                        color: .teal)

                if cleaner.isCleaning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        PKMeter(fraction: cleaner.cleanProgress, color: .blue)
                    }
                }

                Button {
                    cleaner.cleanSelected()
                } label: {
                    Label(cleaner.isCleaning ? "Cleaning…" : "Clean \(CleanupFS.format(cleaner.selectedBytes))",
                          systemImage: "sparkles")
                }
                .buttonStyle(ChipButtonStyle(isSelected: true))
                .disabled(cleaner.selectedCount == 0 || cleaner.isScanning || cleaner.isCleaning)
                .opacity(cleaner.selectedCount == 0 || cleaner.isScanning ? 0.5 : 1)
                .help("Moves the selected items to the Trash")
            }
        }
    }

    private var subtitle: String {
        if cleaner.isScanning { return "Measuring \(cleaner.scanningTitle ?? "")…" }
        if let date = cleaner.lastScan { return "Scanned " + date.formatted(date: .omitted, time: .shortened) }
        return "Caches, logs and build files"
    }
}

// MARK: - Categories

private struct CleanerCategoriesCard: View {
    private let cleaner = DiskCleaner.shared

    var body: some View {
        PKCard {
            ForEach(Array(cleaner.categories.enumerated()), id: \.element.id) { index, category in
                if index > 0 { PKDivider() }
                CleanerCategoryRow(category: category)
            }
        }
    }
}

private struct CleanerCategoryRow: View {
    let category: CleanerCategory
    private let cleaner = DiskCleaner.shared
    @State private var expanded = false

    private static let shownItems = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                CleanupCheckbox(isOn: category.isFullySelected || category.isPartlySelected,
                                isEnabled: !category.bulkItems.isEmpty && !cleaner.isCleaning) {
                    cleaner.toggleCategory(category.kind)
                }
                .overlay {
                    // A dash for "some items selected".
                    if category.isPartlySelected {
                        Image(systemName: "minus.square.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Appearance.shared.accentColor)
                            .allowsHitTesting(false)
                    }
                }

                Image(systemName: category.kind.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(category.kind.color)
                    .frame(width: 18)

                Button {
                    withAnimation(PKMotion.shift) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(category.kind.title)
                                .font(.system(size: 12))
                            Text(detail)
                                .font(.system(size: 10))
                                .foregroundStyle(category.isUnreadable ? Color.orange : Color.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(CleanupFS.format(category.totalBytes))
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .opacity(category.items.isEmpty ? 0 : 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PKPressStyle())
                .disabled(category.items.isEmpty)
            }

            if expanded && !category.items.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    // The biggest items, plus anything locked or needing review, so nothing
                    // risky hides among the "smaller items".
                    let shown = category.items.enumerated()
                        .filter { $0.offset < Self.shownItems || $0.element.caution != nil || $0.element.lockedReason != nil }
                        .map(\.element)
                    ForEach(shown) { item in
                        CleanerItemRow(item: item, kind: category.kind)
                    }
                    if category.items.count > shown.count {
                        let shownIDs = Set(shown.map(\.id))
                        let rest = category.items.filter { !shownIDs.contains($0.id) }
                        let restBytes = rest.reduce(Int64(0)) { $0 + $1.size }
                        Text("+ \(rest.count) smaller item\(rest.count == 1 ? "" : "s") · \(CleanupFS.format(restBytes)) (follow the category checkbox)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let root = category.kind.roots.first(where: CleanupFS.exists) {
                        Button("Show in Finder") { cleaner.revealInFinder(root) }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                    }
                }
                .padding(.leading, 26)
            }
        }
        .padding(10)
    }

    private var detail: String {
        if category.isUnreadable && category.items.isEmpty {
            return "macOS didn't allow access"
        }
        if category.items.isEmpty { return "Nothing to clean" }
        let locked = category.items.filter { $0.lockedReason != nil }.count
        let review = category.kind.isReviewCategory ? 0 : category.cautionCount
        var parts: [String] = []
        if locked > 0 { parts.append("\(locked) in use · skipped") }
        if review > 0 { parts.append("\(review) to review · not selected") }
        return parts.isEmpty ? category.kind.note : parts.joined(separator: " · ")
    }
}

private struct CleanerItemRow: View {
    let item: CleanerItem
    let kind: CleanerCategoryID
    private let cleaner = DiskCleaner.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            CleanupCheckbox(isOn: item.isSelected, isEnabled: item.lockedReason == nil && !cleaner.isCleaning) {
                cleaner.toggleItem(item.id, in: kind)
            }
            // Clicking the name opens the folder in Finder.
            Button {
                cleaner.openInFinder(item.url)
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(item.name)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .underline(hovering)
                            if hovering {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let reason = item.lockedReason {
                            Text(reason)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                        } else if let caution = item.caution {
                            Label(caution, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.yellow)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    Text(CleanupFS.format(item.size))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(item.lockedReason == nil ? Color.primary : Color.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PKPressStyle())
            .onHover { inside in withAnimation(PKMotion.hover) { hovering = inside } }
        }
        .help("Open " + CleanupFS.displayPath(item.url) + " in Finder")
        .contextMenu {
            Button("Open in Finder") { cleaner.openInFinder(item.url) }
            Button("Reveal in Enclosing Folder") { cleaner.revealInFinder(item.url) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
        }
    }
}

// MARK: - Trash

private struct CleanerTrashCard: View {
    private let cleaner = DiskCleaner.shared

    var body: some View {
        PKCard {
            PKCardSection {
                PKStatRow(
                    symbol: "trash.fill",
                    color: .red,
                    title: "Trash",
                    subtitle: subtitle,
                    value: cleaner.trashBytes.map(CleanupFS.format) ?? "—"
                )
                Button {
                    cleaner.emptyTrash()
                } label: {
                    Label(cleaner.isEmptyingTrash ? "Emptying…" : "Empty Trash…", systemImage: "trash")
                }
                .buttonStyle(ChipButtonStyle(isSelected: false, isDestructive: true))
                .disabled(cleaner.isEmptyingTrash || cleaner.isCleaning || (cleaner.trashReadable && cleaner.trashCount == 0))
                .help("Permanently erases everything in the Trash (asks first)")
            }
        }
    }

    private var subtitle: String {
        if !cleaner.trashReadable { return "Size needs Full Disk Access" }
        if cleaner.trashBytes == nil { return "Not measured yet" }
        return cleaner.trashCount == 0 ? "Empty" : "\(cleaner.trashCount) item\(cleaner.trashCount == 1 ? "" : "s") · erased only when emptied"
    }
}

// MARK: - Reminder

private struct CleanerReminderCard: View {
    private let reminder = CleanupReminder.shared

    var body: some View {
        PKCard {
            PKCardSection {
                HStack(spacing: 9) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.purple)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Remind me to clean weekly")
                            .font(.system(size: 12))
                        if let due = reminder.nextDue {
                            Text(reminder.isDue ? "Due now" : "Next: " + due.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 10))
                                .foregroundStyle(reminder.isDue ? Color.orange : Color.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    Toggle("Remind me to clean weekly",
                           isOn: Binding(get: { reminder.isEnabled }, set: { reminder.isEnabled = $0 }))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }
            }
        }
    }
}
