# Dynamic Island

An installable Tool Store tool that turns the notch into a live island. It only uses what
PocketknifeKit already offers (`PKKitAPI = 1`), so it loads into Pocketknife like any other tool.

## Layout

```
DynamicIslandPlugin.swift / DynamicIslandModule.swift   entry point, Settings page, Quick Panel actions
Model/     IslandConfig (every setting, presets, tolerant decoding), IslandSettings (saved JSON),
           IslandActivity (what an activity is), IslandCenter (which one shows, open/closed)
Window/    NotchGeometry, IslandWindow (panel + per-display controller), IslandController
           (windows per display, starts/stops sources to match settings, full screen, shortcuts)
Views/     IslandShape, GlyphView (+ Core Animation waveform), IslandRootView, IslandExpandedView
Sources/   one file per thing the island watches; each starts only when its feature is on
Settings/  the Settings page, Try It samples, the popover's Utilities panel
Resources/Island/island-notify   command-line helper for scripts, Shortcuts and coding agents
```

## Performance rules

- No polling. Everything is pushed by the system: IOKit power notifications, CoreAudio and
  CoreMediaIO listeners, IOBluetooth notifications, EventKit change notifications, file-system
  events, distributed notifications, and one long-lived mediaremote-adapter stream.
  The one exception is the Runaway App Alert (every 30 s, off by default).
- A feature that's switched off is stopped by `IslandController.applySources()`, so it costs
  nothing.
- The waveform is a Core Animation animation (runs in the window server). Counters are
  system-drawn timer text. Progress and lyrics redraw only while the island is open.
- The window is never resized while animating; the shape animates inside a fixed transparent
  panel, and clicks on its transparent parts pass through to what's below.
- Windows and sources are rebuilt after wake and display changes.

Check it with Activity Monitor's Energy tab, or `top -stats pid,command,cpu,idlew -o cpu`,
and the CPU line on the Settings page.

## Now Playing from every app

Since macOS 15.4 apps can't read Now Playing directly. Without extra setup the island supports
Music and Spotify. For every app (browsers too), run:

```sh
brew install cmake
Scripts/fetch-mediaremote-adapter.sh
```

This puts [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) in
`Resources/Island/MediaRemoteAdapter/`, which ships with the bundle on the next build.

## Needs from the app

Bluetooth and Calendar access need keys in Pocketknife's own Info.plist
(`NSBluetoothAlwaysUsageDescription`, `NSCalendarsFullAccessUsageDescription`) and the
calendars entitlement. Those were added in Pocketknife 0.3. On older builds those two features
show "Needs a newer Pocketknife" and stay off, instead of crashing the app.

## Posting from scripts and agents

```sh
island-notify --title "Build" --message "Finished in 42 s" --symbol hammer.fill --color green
```

Settings ▸ Dynamic Island ▸ Scripts, Shortcuts & AI Agents has buttons that copy the helper's
path and a ready-made Claude Code hook.
