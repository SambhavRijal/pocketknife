import AVFoundation
import SwiftUI
import PocketknifeKit

/// Broad acoustic character of a mechanical switch profile.
enum SwitchAcousticProfile: String, CaseIterable, Identifiable, Codable {
    case thock
    case creamy
    case clack
    case tactile
    case clicky

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thock: "Thock"
        case .creamy: "Creamy"
        case .clack: "Clack"
        case .tactile: "Tactile"
        case .clicky: "Clicky"
        }
    }

    var color: Color {
        switch self {
        case .thock: .indigo
        case .creamy: .orange
        case .clack: .cyan
        case .tactile: .teal
        case .clicky: .pink
        }
    }
}

/// Curated mechanical keyboard switch sound pack bundled with Pocketknife.
///
/// Each pack folder in `Resources/KeyboardSounds/<id>/` may contain `generic_0…5`, `space`, `enter`,
/// `backspace`, `shift` and `release_0…2`, `release_space`, `release_enter`, `release_backspace`.
/// Missing files fall back to the generic recordings.
struct KeyboardSoundPack: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let profile: SwitchAcousticProfile
    let feelLabel: String
    let hasNativeRelease: Bool
    let sourceCredit: String

    static let all: [KeyboardSoundPack] = [
        KeyboardSoundPack(
            id: "holy-pandas",
            name: "Holy Panda",
            subtitle: "Deep tactile bump with a rounded bottom-out",
            profile: .thock,
            feelLabel: "67g Tactile",
            hasNativeRelease: true,
            sourceCredit: "Thomas Lai (MIT)"
        ),
        KeyboardSoundPack(
            id: "leobog-reaper",
            name: "LEOBOG Reaper",
            subtitle: "Studio-mic'd creamy linear with a marbly thock",
            profile: .creamy,
            feelLabel: "45g Linear",
            hasNativeRelease: true,
            sourceCredit: "Josh Comeau / Dimitri Bouriez (MIT)"
        ),
        KeyboardSoundPack(
            id: "topre-purple-hybrid-pbt",
            name: "Topre Purple Hybrid",
            subtitle: "Silenced electro-capacitive dome thock on PBT",
            profile: .thock,
            feelLabel: "45g Topre",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "cream-travel",
            name: "NK Cream Travel",
            subtitle: "Full-travel POM housing with a rich creamy clack",
            profile: .creamy,
            feelLabel: "55g Linear",
            hasNativeRelease: true,
            sourceCredit: "MechSim (MIT)"
        ),
        KeyboardSoundPack(
            id: "eg-oreo",
            name: "EG Oreo",
            subtitle: "Warm, muted tactile with a soft dampened return",
            profile: .thock,
            feelLabel: "55g Tactile",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "cherrymx-blue-pbt",
            name: "Cherry MX Blue",
            subtitle: "Sharp click-jacket snap on thick PBT caps",
            profile: .clicky,
            feelLabel: "60g Clicky",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "cherrymx-brown-pbt",
            name: "Cherry MX Brown",
            subtitle: "The classic, balanced office tactile",
            profile: .tactile,
            feelLabel: "55g Tactile",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "cherrymx-red-abs",
            name: "Cherry MX Red",
            subtitle: "Light, fast linear clack on ABS keycaps",
            profile: .clack,
            feelLabel: "45g Linear",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "cherrymx-black-pbt",
            name: "Cherry MX Black",
            subtitle: "Heavy-spring linear with a firm PBT bottom-out",
            profile: .clack,
            feelLabel: "60g Linear",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "eg-crystal-purple",
            name: "EG Crystal Purple",
            subtitle: "Crisp, bright tactile with a clean upper-mid snap",
            profile: .tactile,
            feelLabel: "55g Tactile",
            hasNativeRelease: false,
            sourceCredit: "Mechvibes (CC BY 4.0)"
        ),
        KeyboardSoundPack(
            id: "turquoise",
            name: "Turquoise",
            subtitle: "Snappy full-travel press with a lively upstroke",
            profile: .clack,
            feelLabel: "62g Tactile",
            hasNativeRelease: true,
            sourceCredit: "MechSim (MIT)"
        ),
    ]

    static let defaultPack = all[0]

    static func find(_ id: String) -> KeyboardSoundPack {
        all.first { $0.id == id } ?? defaultPack
    }

    /// The pack `offset` steps away in the list, wrapping around.
    func neighbour(_ offset: Int) -> KeyboardSoundPack {
        let packs = Self.all
        let index = packs.firstIndex(of: self) ?? 0
        return packs[((index + offset) % packs.count + packs.count) % packs.count]
    }
}

/// 4-band equalizer curves tailored for mechanical keyboard acoustics.
enum KeyboardSoundEQPreset: String, CaseIterable, Identifiable, Codable {
    case flat
    case deepThock
    case creamy
    case marbly
    case crispClack
    case deskMat
    case muted
    case custom

    var id: String { rawValue }

    /// Presets you can pick directly (Custom appears once you move a band).
    static let selectable: [KeyboardSoundEQPreset] = [.flat, .deepThock, .creamy, .marbly, .crispClack, .deskMat, .muted]

    var title: String {
        switch self {
        case .flat: "Flat"
        case .deepThock: "Deep Thock"
        case .creamy: "Creamy"
        case .marbly: "Marbly"
        case .crispClack: "Crisp Clack"
        case .deskMat: "Desk Mat"
        case .muted: "O-Ring Muted"
        case .custom: "Custom"
        }
    }

    /// (Bass 105 Hz, Body 340 Hz, Presence 2.6 kHz, Air 7.5 kHz) in dB.
    var gains: (bass: Double, body: Double, presence: Double, air: Double) {
        switch self {
        case .flat: (0, 0, 0, 0)
        case .deepThock: (8.5, 4.0, -3.5, -6.0)
        case .creamy: (4.5, 5.5, -1.5, -4.0)
        case .marbly: (2.5, 3.0, 2.5, -2.0)
        case .crispClack: (-1.5, 1.0, 5.0, 4.0)
        case .deskMat: (6.0, 2.5, -4.5, -8.0)
        case .muted: (-2.0, 1.5, -6.0, -9.0)
        case .custom: (0, 0, 0, 0)
        }
    }
}

/// The space the keyboard is heard in (a small reverb after the EQ).
enum KeyboardRoom: String, CaseIterable, Identifiable, Codable {
    case off
    case desk
    case room
    case hall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Dry"
        case .desk: "Desk"
        case .room: "Room"
        case .hall: "Hall"
        }
    }

    var detail: String {
        switch self {
        case .off: "Straight from the switch, no reflections. Lowest latency."
        case .desk: "A short wooden-desk bounce that rounds off each stroke."
        case .room: "A small, lived-in room around the keyboard."
        case .hall: "A big, open space. Fun, not subtle."
        }
    }

    var reverbPreset: AVAudioUnitReverbPreset? {
        switch self {
        case .off: nil
        case .desk: .smallRoom
        case .room: .mediumRoom
        case .hall: .mediumHall
        }
    }

    /// Wet/dry mix (0–100) when the amount slider is at 100%.
    var maxWetMix: Double {
        switch self {
        case .off: 0
        case .desk: 35
        case .room: 42
        case .hall: 50
        }
    }
}

/// How the generic recordings are handed out to keys.
enum KeyboardVoicing: String, CaseIterable, Identifiable, Codable {
    case perKey
    case random

    var id: String { rawValue }

    var title: String {
        switch self {
        case .perKey: "Per key"
        case .random: "Random"
        }
    }

    var detail: String {
        switch self {
        case .perKey: "Every key keeps its own recording and a slightly different pitch, like a real board."
        case .random: "Each press picks a fresh recording, never the same one twice in a row."
        }
    }
}

/// Logical key category mapped to distinct recordings in each pack.
enum KeyboardKeyKind: String, CaseIterable {
    case generic
    case space
    case enter
    case backspace
    case shift
}

/// Where keys sit on a Mac keyboard, used for sound choice and stereo position.
enum KeyboardKeyMap {
    static func kind(for keyCode: UInt16) -> KeyboardKeyKind {
        switch keyCode {
        case 49: .space
        case 36, 76: .enter
        case 51, 117: .backspace
        case 54, 55, 56, 57, 58, 59, 60, 61, 62, 63: .shift
        default: .generic
        }
    }

    /// -1 (far left) … +1 (far right); the stereo width setting scales it.
    static func pan(for keyCode: UInt16) -> Float {
        switch keyCode {
        case 53, 50, 48, 57, 56, 59, 58, 55, 63, 18, 12, 0, 6, 122: -0.45
        case 19, 13, 1, 7, 20, 14, 2, 8, 120, 99: -0.28
        case 21, 15, 3, 9, 23, 17, 5, 11, 118, 96: -0.12
        case 22, 16, 4, 45, 49, 97, 98: 0.0
        case 26, 32, 38, 46, 28, 34, 40, 43, 100, 101: 0.16
        case 25, 31, 37, 47, 29, 35, 41, 44, 109, 103: 0.30
        case 27, 24, 51, 33, 30, 42, 39, 36, 60, 54, 61, 62, 111, 117, 115, 119, 116, 121: 0.45
        case 123, 124, 125, 126, 76: 0.55
        default: 0.0
        }
    }
}
