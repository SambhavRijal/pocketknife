# Installable tools

Tools in this folder aren't built into Pocketknife. Each one is a loadable `.bundle` that people
install from **Settings ▸ Tool Store**, which downloads it, checks it, and loads it while the app
is running.

## How a tool is put together

```
Plugins/<Tool>/
  <Tool>Plugin.swift     entry point: @objc(PK<Tool>Plugin) class conforming to PocketknifePluginEntry
  <Tool>Module.swift     a PocketknifeModule: its tiles, Utilities row, Settings page, Quick Panel actions
  …                      the tool's own code
  Resources/             files copied into the bundle (load them with Bundle(for: <Tool>Plugin.self))
  store.json             how the Tool Store lists it (name, summary, symbol, colour, category, permissions)
```

A tool only imports **PocketknifeKit** (which also brings KeyboardShortcuts). It never names the
app's own types; for things like closing the popover or opening Settings it uses `PocketknifeHost`.

## Adding a tool

1. Create `Plugins/<Tool>/` with the files above (copy `Plugins/KeyboardSounds` as a template).
2. Add a `<Tool>Plugin` bundle target to `project.yml`, copying `KeyboardSoundsPlugin`: change
   the paths, `PRODUCT_NAME`, bundle id, `NSPrincipalClass` and `PKPluginID`.
   Also add it to the app's dependencies (`link: false`, `embed: false`) so ⌘B builds it.
3. `xcodegen generate`, build, then in a **Debug** run open Settings ▸ Tool Store ▸
   *Local builds* ▸ **Install This Build**.

## Publishing

Pushing a version tag runs the release workflow, which builds every tool with
`Scripts/package-tools.sh`, signs it with the same certificate as the app, and attaches
`catalog.json` plus one zip per tool to the GitHub Release. The app reads the catalog from
`releases/latest/download/catalog.json`.

Tools also update on their own, without an app release: pushing a change under `Plugins/` to
`main` runs `.github/workflows/tools.yml`, which rebuilds the tools and replaces `catalog.json`
and the zips on the latest release. Versions are automatic — `Scripts/package-tools.sh` takes the
major.minor of the tool's `MARKETING_VERSION` and adds one patch step per commit that changed
`Plugins/<Tool>/`, so every pushed change shows **Update** in the store. The latest commit's
message (subject and bullet lines) becomes the store's *What's New*, unless `store.json` has its
own `whatsNew`. Raise `MARKETING_VERSION` by hand only for a bigger jump (1.0.x → 1.1.0).

If PocketknifeKit changed since the latest release, the workflow skips publishing: tools built
against the new Kit need the new app, so they go out with the next `v*` tag instead.

If a change to PocketknifeKit would break already-built tools, raise
`PocketknifeKitInfo.apiVersion` (and `PKKitAPI` in every tool target). Older apps then show
those tools as needing a Pocketknife update instead of loading them.

Tools are compiled against the exact stored properties of PocketknifeKit's public structs, so
don't add or remove any there; put new state in a private view inside.

To move like the rest of the app, a tool compiles its own copy of `PocketknifeKit/UI/PKMotion.swift`
(add it to the target's `sources`, as RadialMenu does) and uses its names instead of raw durations.
Its own copy, so the tool still loads in a Pocketknife from before PKMotion.

## Testing a catalog locally

```sh
Scripts/package-tools.sh "file://$PWD/build-store"
defaults write com.sambhavrijal.Pocketknife store.catalogURL "file://$PWD/build-store/catalog.json"
# undo: defaults delete com.sambhavrijal.Pocketknife store.catalogURL
```
