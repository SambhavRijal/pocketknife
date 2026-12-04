# Pocketknife

A macOS menu bar utility (macOS 14+). It has no Dock icon, just a grid of small tools in the menu bar.

## Project layout

```
project.yml                  XcodeGen spec → generates Pocketknife.xcodeproj
Config/                      Info.plist (LSUIElement, usage strings) + entitlements (no sandbox)
Pocketknife/
  App/                       @main app, AppDelegate, shared AppState
  Core/                      ToolID (tool catalog), ToolSettings, ToolRunner, Hotkeys, LaunchAtLogin
  Core/Permissions/          Screen Recording / Accessibility / Camera / Location helper
  UI/                        Menu popover, Toast HUD, Settings window
  Tools/<Tool>/              One folder per tool (added step by step)
```

## Build

```sh
brew install xcodegen          # once
xcodegen generate              # after adding/removing files or editing project.yml
open Pocketknife.xcodeproj
```

The `.xcodeproj` is generated, so don't edit it by hand. Re-run `xcodegen generate` whenever files are added.

Signing: set `DEVELOPMENT_TEAM` in `project.yml` (or pick your team under Signing & Capabilities). With a
stable signature, macOS keeps the privacy permissions you've granted between rebuilds.

## Install via Homebrew

```sh
brew install --cask SambhavRijal/tap/pocketknife
```

To update later:

```sh
brew upgrade --cask pocketknife
```

Pocketknife also checks GitHub Releases for updates automatically (or via **Settings ▸ About ▸ Check for Updates**), displays release notes, and can upgrade & relaunch in-place.

## Releasing via GitHub + Personal Homebrew Tap

1. **Create two GitHub repositories** under your account:
   - `pocketknife` (this repository)
   - `homebrew-tap` (holds `Casks/pocketknife.rb`, template in [`Packaging/homebrew/Casks/pocketknife.rb`](Packaging/homebrew/Casks/pocketknife.rb))
2. **Verify your GitHub repo slug** in [`Config/Info.plist`](Config/Info.plist) under `PocketknifeGitHubRepo` (defaults to `SambhavRijal/pocketknife`) so the in-app updater checks the right repository.
3. **(Optional) Auto-update the tap from GitHub Actions**:
   - Create a fine-grained Personal Access Token with **Contents: Read & write** access on `homebrew-tap`.
   - Add it as the `HOMEBREW_TAP_TOKEN` secret in `pocketknife` (**Settings ▸ Secrets and variables ▸ Actions**).
   - *(If omitted, the workflow still builds the release and prints the generated cask in the run summary so you can paste it into `homebrew-tap` manually.)*
4. **Publish a release** by pushing a version tag:

```sh
git tag v0.1.0
git push origin v0.1.0
```

GitHub Actions (`.github/workflows/release.yml`) builds a universal (`arm64` + `x86_64`) ad-hoc signed `.app` (no Apple notarization required), uploads `Pocketknife-<version>.zip` to GitHub Releases with generated release notes, and updates `Casks/pocketknife.rb` in `homebrew-tap` with `postflight` stripping `com.apple.quarantine`.

## Build order

1. ✅ Skeleton: menu bar app, popover grid, Settings, permissions helper, hotkeys, launch at login
2. Keep Awake → Battery Health → Color Picker
3. Clean Keyboard → Clean Screen
4. Grab Text (OCR)
5. Wi-Fi Password + QR → Camera QR scanner + join
6. Lid-Closed Awake
