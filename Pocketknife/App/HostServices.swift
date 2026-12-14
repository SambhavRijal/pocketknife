import AppKit
import PocketknifeKit

/// Connects `PocketknifeHost` to the app shell's own types. Called first thing at launch.
@MainActor
enum HostServices {
    static func install() {
        PocketknifeHost.dismissPopover = { MenuBarPopover.dismiss() }
        PocketknifeHost.openSettings = { SettingsWindowController.shared.show(pane: $0) }
        PocketknifeHost.rememberSettingsForRelaunch = { SettingsWindowController.shared.rememberForRelaunch() }
        PocketknifeHost.popoverFrame = { MenuBarPopover.lastFrame }
        PocketknifeHost.requestTab = { AppState.shared.requestedTab = $0 }
        PocketknifeHost.isKeyboardLocked = { CleaningSession.shared.isActive || KeyboardLock.shared.isLocked }
        PocketknifeHost.isScreenRecording = { ScreenRecorder.shared.isRecording }

        PocketknifeHost.runTool = { ToolRunner.shared.run($0, from: $1) }

        PocketknifeHost.displays = {
            let controller = BrightnessController.shared
            controller.start()
            return controller.displays.map { HostDisplay(id: $0.id, name: $0.name, level: $0.level) }
        }
        PocketknifeHost.setDisplayLevel = { BrightnessController.shared.setLevel($0, onlyFor: $1) }

        PocketknifeHost.isPerAppVolumeSupported = { AppVolumeMixer.isPerAppVolumeSupported }
        PocketknifeHost.audioApps = {
            let mixer = AppVolumeMixer.shared
            mixer.start()
            return mixer.apps.map { HostAudioApp(id: $0.id, bundleID: $0.bundleID, name: $0.name) }
        }
        PocketknifeHost.appVolume = {
            let setting = AppVolumeMixer.shared.volumeSetting(for: $0)
            return HostAppVolume(level: setting.level, isMuted: setting.isMuted)
        }
        PocketknifeHost.setAppVolume = { AppVolumeMixer.shared.setLevel($0, for: $1) }
        PocketknifeHost.toggleAppMute = { AppVolumeMixer.shared.toggleMute($0) }
        PocketknifeHost.resetAppVolume = { AppVolumeMixer.shared.reset($0) }
    }
}
