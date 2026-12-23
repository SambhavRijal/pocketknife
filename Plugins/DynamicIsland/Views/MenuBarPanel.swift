import AppKit
import ApplicationServices
import SwiftUI

/// One menu bar icon (a "menu extra") of some app. The element is only a handle for asking that
/// app questions, which is fine from any thread.
struct MenuExtra: Identifiable, @unchecked Sendable {
    let id: String
    let name: String
    let appPath: String?
    let element: AXUIElement
    let isHidden: Bool
}

/// Finds every app's menu bar icons through Accessibility and works out which ones the notch
/// is hiding, so they can be clicked from the island. Every question waits for another app to
/// answer, so none of this runs on the main thread.
enum MenuBarExtras {
    /// Where icons can be seen, in Accessibility's coordinates (top-left of the main display).
    struct Displays: Sendable {
        var frames: [CGRect] = []
        /// The camera housings, one per display that has one.
        var notches: [CGRect] = []

        /// Behind a notch, or pushed off every display.
        func hides(_ icon: CGRect) -> Bool {
            if notches.contains(where: { $0.intersects(icon) }) { return true }
            // Generous at the top and bottom: a menu bar that hides itself slides its icons up.
            return !frames.contains { $0.insetBy(dx: 0, dy: -60).contains(CGPoint(x: icon.midX, y: icon.midY)) }
        }
    }

    @MainActor
    static func displays() -> Displays {
        let screens = NSScreen.screens
        var result = Displays()
        guard let main = screens.first else { return result }
        for screen in screens {
            let frame = screen.frame
            let top = main.frame.maxY - frame.maxY
            result.frames.append(CGRect(x: frame.minX, y: top, width: frame.width, height: frame.height))
            let geometry = NotchGeometry.of(screen)
            if geometry.hasNotch {
                result.notches.append(CGRect(x: geometry.notchMidX - geometry.notchWidth / 2, y: top,
                                             width: geometry.notchWidth, height: geometry.barHeight))
            }
        }
        return result
    }

    static func load(_ displays: Displays) async -> [MenuExtra] {
        await Task.detached(priority: .userInitiated) { find(displays) }.value
    }

    /// Clicks an icon. The answer only comes once its menu is up, or never, so nobody waits for it.
    static func press(_ extra: MenuExtra) {
        Task.detached(priority: .userInitiated) {
            // The island folds away first, so it isn't over the menu.
            try? await Task.sleep(for: .milliseconds(200))
            AXUIElementSetMessagingTimeout(extra.element, 1)
            _ = AXUIElementPerformAction(extra.element, kAXPressAction as CFString)
        }
    }

    /// Asks macOS for the permission and opens the page where it's switched on.
    @MainActor
    static func askForAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Reading

    private static func find(_ displays: Displays) -> [MenuExtra] {
        guard AXIsProcessTrusted() else { return [] }
        var found: [MenuExtra] = []
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me {
            for (index, item) in items(of: app.processIdentifier).enumerated() {
                AXUIElementSetMessagingTimeout(item, 0.2)
                let hidden = frame(of: item).map { displays.hides($0) } ?? false
                found.append(MenuExtra(id: "\(app.processIdentifier)-\(index)",
                                       name: label(of: item) ?? app.localizedName ?? "Menu item",
                                       appPath: app.bundleURL?.path, element: item, isHidden: hidden))
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func items(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar = value("AXExtrasMenuBar", of: app), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        let element = bar as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        return value(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
    }

    private static func label(of item: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let text = value(attribute, of: item) as? String, !text.isEmpty { return text }
        }
        return nil
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = value(kAXPositionAttribute, of: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = value(kAXSizeAttribute, of: element), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}

/// "Behind the Notch": every menu bar icon, the ones the notch hides first, one click to open.
/// It looks again each time it's opened.
struct MenuBarPanel: View {
    /// nil until the first look is done.
    @State private var extras: [MenuExtra]?
    @State private var isAllowed = AXIsProcessTrusted()

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(IslandTheme.shift, value: extras == nil)
            .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if !isAllowed {
            IslandEmptyState(title: "Accessibility isn't allowed",
                             detail: "Pocketknife needs it to find and open the icons the notch hides.",
                             symbol: "hand.raised.fill",
                             action: .init(title: "Open Settings", run: allow))
        } else if let extras {
            if extras.isEmpty {
                IslandEmptyState(title: "No icons found", detail: "Icons in your menu bar show up here.",
                                 symbol: "menubar.rectangle")
            } else {
                MenuExtraList(extras: extras).transition(IslandTheme.swapTransition)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 56)
                .accessibilityLabel("Looking for icons")
        }
    }

    private func allow() {
        IslandCenter.shared.collapse()
        MenuBarExtras.askForAccess()
    }

    private func load() async {
        isAllowed = AXIsProcessTrusted()
        guard isAllowed else { return }
        let found = await MenuBarExtras.load(MenuBarExtras.displays())
        guard !Task.isCancelled else { return }
        extras = found
    }
}

/// The hidden icons, then the rest.
private struct MenuExtraList: View {
    let extras: [MenuExtra]

    var body: some View {
        let hidden = extras.filter(\.isHidden)
        let visible = extras.filter { !$0.isHidden }
        FittedScroll(maxHeight: 260) {
            VStack(alignment: .leading, spacing: IslandTheme.spaceM) {
                if hidden.isEmpty {
                    heading("Nothing is hidden right now")
                } else {
                    MenuExtraGroup(title: "Hidden by the notch", extras: hidden)
                }
                if !visible.isEmpty {
                    MenuExtraGroup(title: "Also in the menu bar", extras: visible)
                }
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(IslandTheme.font(.body))
            .foregroundStyle(IslandTheme.ink)
    }
}

private struct MenuExtraGroup: View {
    let title: String
    let extras: [MenuExtra]
    private let columns = [GridItem(.adaptive(minimum: 68), spacing: IslandTheme.rowSpacing)]

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.rowSpacing) {
            Text(title)
                .font(IslandTheme.font(.caption))
                .foregroundStyle(IslandTheme.inkFaint)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: IslandTheme.rowSpacing) {
                ForEach(extras) { MenuExtraTile(extra: $0) }
            }
        }
    }
}

private struct MenuExtraTile: View {
    let extra: MenuExtra
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(spacing: IslandTheme.spaceXS) {
                Image(nsImage: AppIconCache.icon(for: extra.appPath ?? ""))
                    .resizable()
                    .frame(width: 22, height: 22)
                Text(extra.name)
                    .font(IslandTheme.font(.caption))
                    .foregroundStyle(IslandTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, IslandTheme.spaceS)
            .frame(maxWidth: .infinity)
            .islandCard(hovering ? IslandTheme.surfaceHover : IslandTheme.surface)
            .contentShape(RoundedRectangle(cornerRadius: IslandTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(IslandTheme.hover, value: hovering)
        .help(extra.name)
        .accessibilityLabel(extra.name)
    }

    private func open() {
        IslandCenter.shared.collapse()
        MenuBarExtras.press(extra)
    }
}
