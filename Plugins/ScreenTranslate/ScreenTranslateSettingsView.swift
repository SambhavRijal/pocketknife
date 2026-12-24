import KeyboardShortcuts
import SwiftUI
import PocketknifeKit

/// Settings ▸ Screen Translate.
struct ScreenTranslateSettingsView: View {
    @Bindable private var settings = ScreenTranslateSettings.shared
    private let translator = ScreenTranslator.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "translate")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.teal.gradient))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Translate").font(.system(size: 14, weight: .semibold))
                        Text("Click once and every piece of text on screen, in any app, image or video, is replaced by its \(ScreenTranslateSettings.name(of: settings.targetLanguage)) version in the same place.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(translator.isActive ? "Show Original" : "Translate Screen") {
                        if translator.isActive {
                            translator.dismiss()
                        } else {
                            Task {
                                guard await Permissions.shared.ensure([.screenRecording], for: .screenTranslate) else { return }
                                PocketknifeHost.dismissPopover()
                                translator.toggle()
                            }
                        }
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("Shortcut") {
                    KeyboardShortcuts.Recorder(for: .init("tool.screenTranslate"))
                }
                Toggle("Show in menu bar", isOn: $settings.showInMenuBar)
            } footer: {
                Text("Menu bar icon: click to translate, ⌥-click for Live, right-click for options. While translated, hold ⌥ to see the original.")
            }

            Section("Languages") {
                Picker("Translate into", selection: $settings.targetLanguage) {
                    ForEach(ScreenTranslateSettings.languages) { Text($0.name).tag($0.id) }
                }
                Picker("Text on screen is in", selection: $settings.sourceLanguage) {
                    Text("Detect automatically").tag("auto")
                    Divider()
                    ForEach(ScreenTranslateSettings.languages) { Text($0.name).tag($0.id) }
                }
            }

            Section {
                Picker("Mode", selection: $settings.mode) {
                    ForEach(ScreenTranslateSettings.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if settings.mode == .live {
                    LabeledContent("Check moving pictures every") {
                        HStack {
                            Slider(value: $settings.liveInterval, in: 0.1...2, step: 0.1)
                                .frame(width: 180)
                            Text(String(format: "%.1f s", settings.liveInterval))
                                .monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                Toggle("Match the original's colours", isOn: $settings.matchColors)
            } header: {
                Text("Behaviour")
            } footer: {
                Text(settings.mode.detail)
            }

            Section {
                Toggle("Translate the page itself in browsers (new)", isOn: $settings.translatesPages)
            } header: {
                Text("Browsers")
            } footer: {
                Text("In Live mode, a website's own text is replaced, so it keeps its fonts, badges and layout, and changes back when you stop. Text in pictures and anything else the page can't change is translated over it. Needs two things, once for each browser: allow Pocketknife to control it when macOS asks, and turn on View ▸ Developer ▸ Allow JavaScript from Apple Events in its menu (in Safari: Settings ▸ Developer). That switch lets any app you allow to control the browser run scripts in its pages. Pages are translated on this Mac; what you type is never changed. If a site copies its own text into an edit field, check that field before saving, as it could get the translation. Without it, translations are drawn over the page.")
            }

            if #available(macOS 15.0, *) {
                LanguagePacksSection(target: settings.targetLanguage)
            } else {
                Section {
                    Label("Screen Translate needs macOS 15 Sequoia or later for Apple's on-device translation.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Label("Everything happens on your Mac: the screen and web pages are read here and translated with Apple's offline translation. Nothing is uploaded or saved.", systemImage: "lock.shield")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 680)
        .pkAccent()
    }
}

/// Which languages can be translated offline into the target, with Download buttons.
@available(macOS 15.0, *)
private struct LanguagePacksSection: View {
    let target: String
    @State private var statuses: [String: TranslationEngine.Availability] = [:]
    /// The fast model on its own, where macOS has a choice of two.
    @State private var fast: [String: TranslationEngine.Availability] = [:]
    @State private var refresh = 0

    private var sources: [ScreenTranslateSettings.Language] {
        ScreenTranslateSettings.languages.filter { !ScreenTranslator.sameLanguage($0.id, target) }
    }

    var body: some View {
        Section {
            ForEach(sources) { language in
                LabeledContent(language.name) {
                    switch statuses[language.id] {
                    case .installed where fast[language.id] == .needsDownload:
                        HStack(spacing: 8) {
                            Text("Ready, but slow").foregroundStyle(.secondary)
                            LanguageDownloadButton(source: language.id, target: target, fast: true) {
                                ScreenTranslator.shared.languagesChanged()
                                refresh += 1
                            }
                            .help("Download Apple's fast model for this language, about 15 times quicker")
                        }
                    case .installed:
                        Label("Ready", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .labelStyle(.titleAndIcon)
                    case .needsDownload:
                        LanguageDownloadButton(source: language.id, target: target) {
                            ScreenTranslator.shared.languagesChanged()
                            refresh += 1
                        }
                    case .unsupported:
                        Text("Not available").foregroundStyle(.secondary)
                    case nil:
                        ProgressView().controlSize(.small)
                    }
                }
            }
        } header: {
            Text("Offline languages into \(ScreenTranslateSettings.name(of: target))")
        } footer: {
            Text("Download a language's fast model to have it translated instantly. Text in a language that isn't downloaded is left as it is. You can also manage these in System Settings ▸ General ▸ Language & Region ▸ Translation Languages.")
        }
        .task(id: "\(target)-\(refresh)") {
            var result: [String: TranslationEngine.Availability] = [:], quick: [String: TranslationEngine.Availability] = [:]
            for language in sources {
                result[language.id] = await TranslationEngine.shared.availability(from: language.id, to: target)
                quick[language.id] = await TranslationEngine.shared.fastAvailability(from: language.id, to: target)
            }
            fast = quick
            statuses = result
        }
    }
}
