import AppKit

/// Single entry point for launching a tool, from the popover, a global hotkey, the radial menu
/// or the Quick Panel. What each tool does lives in its `ToolDescriptor`.
@MainActor
final class ToolRunner {
    static let shared = ToolRunner()

    enum Source {
        case menu
        case hotkey
    }

    private init() {}

    func run(_ tool: ToolID, from source: Source) {
        guard let descriptor = ToolCatalog.descriptor(for: tool) else { return }

        guard ToolSettings.shared.isEnabled(tool) else {
            if source == .hotkey {
                Toast.shared.show("\(tool.title) is turned off", message: "Enable it in Pocketknife Settings ▸ Tools", symbol: "nosign")
            }
            return
        }

        if source == .menu && descriptor.dismissesMenu {
            MenuBarPopover.dismiss()
        }

        Task {
            guard await Permissions.shared.ensure(descriptor.requiredPermissions, for: tool) else { return }
            descriptor.run(source)
        }
    }
}
