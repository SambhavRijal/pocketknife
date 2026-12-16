import AppKit
import ApplicationServices
import SwiftUI

/// One menu bar icon (a "menu extra") of some app.
struct MenuExtra: Identifiable {
    let id: String
    let name: String
    let appPath: String?
    let element: AXUIElement
    let isHidden: Bool
}

/// Finds every app's menu bar icons through Accessibility and works out which ones the notch
/// is hiding, so they can be clicked from the island.
enum MenuBarExtras {
    static func load(notchMinX: CGFloat, notchMaxX: CGFloat, screenMaxX: CGFloat) -> [MenuExtra] {
        guard AXIsProcessTrusted() else { return [] }
        var found: [MenuExtra] = []
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != me {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(axApp, 0.2)
            var barValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &barValue) == .success,
                  let barValue else { continue }
            let bar = barValue as! AXUIElement
            var childrenValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenValue) == .success,
                  let items = childrenValue as? [AXUIElement] else { continue }
            for (index, item) in items.enumerated() {
                let frame = Self.frame(of: item)
                let hidden = frame.map { $0.maxX > notchMinX && $0.minX < notchMaxX || $0.minX >= screenMaxX || $0.maxX <= 0 } ?? false
                let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
                    .lazy.compactMap { Self.string(item, $0) }.first { !$0.isEmpty }
                found.append(MenuExtra(id: "\(app.processIdentifier)-\(index)",
                                       name: label ?? app.localizedName ?? "Menu item",
                                       appPath: app.bundleURL?.path, element: item, isHidden: hidden))
            }
        }
        return found.sorted { ($0.isHidden ? 0 : 1, $0.name) < ($1.isHidden ? 0 : 1, $1.name) }
    }

    static func press(_ extra: MenuExtra) {
        AXUIElementPerformAction(extra.element, kAXPressAction as CFString)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}

/// "Behind the Notch": every menu bar icon, the ones the notch hides first, one click to open.
struct MenuBarPanel: View {
    @State private var extras: [MenuExtra] = []
    @State private var loaded = false
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !trusted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Allow Accessibility to see the icons the notch hides.")
                        .font(.system(size: 12.5, weight: .semibold))
                    IslandChip(title: "Open Accessibility Settings", symbol: "hand.raised.fill", prominent: true) {
                        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                        trusted = AXIsProcessTrustedWithOptions(options)
                    }
                }
            } else if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else {
                let hidden = extras.filter(\.isHidden)
                Text(hidden.isEmpty ? "Nothing is hidden behind the notch right now."
                     : "\(hidden.count) icon\(hidden.count == 1 ? " is" : "s are") hidden behind the notch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(hidden.isEmpty ? 0.55 : 0.9))
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                        ForEach(extras) { extra in
                            Button {
                                IslandCenter.shared.collapse()
                                MenuBarExtras.press(extra)
                            } label: {
                                VStack(spacing: 3) {
                                    Image(nsImage: extra.appPath.map { NSWorkspace.shared.icon(forFile: $0) }
                                          ?? NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: nil)
                                          ?? NSImage())
                                        .resizable()
                                        .frame(width: 26, height: 26)
                                    Text(extra.name)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(extra.isHidden ? Color.orange.opacity(0.16) : Color.white.opacity(0.06)))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(extra.isHidden ? Color.orange.opacity(0.5) : .clear, lineWidth: 1))
                            }
                            .buttonStyle(IslandPressStyle())
                            .help(extra.name)
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard trusted else { return }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        guard let screen else { return }
        // Accessibility uses top-left coordinates from the main display; x is the same as AppKit's.
        let geometry = NotchGeometry.of(screen)
        let half = max(geometry.notchWidth, 1) / 2
        let minX = screen.frame.midX - half, maxX = screen.frame.midX + half, edge = screen.frame.maxX
        let result = await Task.detached(priority: .userInitiated) {
            MenuBarExtras.load(notchMinX: minX, notchMaxX: maxX, screenMaxX: edge)
        }.value
        extras = result
        loaded = true
    }
}
