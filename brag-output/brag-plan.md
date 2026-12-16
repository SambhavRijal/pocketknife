# Pocketknife — brag plan

## Answers
- **What is it:** a free macOS menu bar app that puts a grid of small everyday tools behind one icon.
- **Who for / what it does:** Mac users (especially developers) who'd otherwise install a separate menu bar app for each small job: grab text, pick a color, keep awake, clean caches, watch CPU.
- **What sets it apart:** one icon instead of a crowded menu bar; free; installs with one Homebrew command; a cleaner that flags risky folders instead of deleting blindly.
- **Most impressive claim:** a whole toolbox behind one menu bar icon, installed with one command.
- **Visual hook:** a crowded menu bar whose icons collapse into a single knife.
- **Real UI to show:** the menu panel (left rail of tabs, Capture tool grid), the Cleaner (Selected size, review flag on JetBrains, Clean button).
- **Tone:** default — punchy, playful, clean, modern launch feel.
- **Share caption:** "Too many menu bar apps? Pocketknife folds them into one."

## Source notes
- SwiftUI app; can't render on Linux, so the panel is rebuilt by hand in HTML from the code: rail 46 pt, content 300 pt, padding 12 pt; tabs Capture, Wi-Fi, Clean, Power, System, Utilities, Display, Audio, Toggles, CPU…Battery; Capture tools Grab Text, Pin to Screen, Screen Ruler, Color Picker, Scan QR, Camera Mirror (titles and descriptions from `ToolID.swift`).
- Cleaner values (App Caches 29.37 GB, JetBrains 10.76 GB, Selected 38.67 GB) are from the author's own screenshot; cache folder names only, no personal data.
- Icons are generic line icons (Lucide, ISC), standing in for SF Symbols.
- No invented numbers, testimonials or claims.

## Identity
Dark navy (#121A2E → #2B3A5C) from the app icon, amber handle (#FFB547 → #F0730E), white plus. Panel: frosted dark glass, purple accent (#B66CFF) as in the author's UI, cyan selected size. Type: Inter.

## Music
120 BPM, A minor (Am – F – C – G, one chord per bar), 4/4. Beat = 0.5 s, bar = 2 s. Kick on every beat from bar 2, hats on 8ths, bass on roots, soft pad, pluck motif. SFX (whoosh, soft clicks, a chime) pitched to A and placed on the grid. All cuts on beats.

## Storyboard (20.0 s, 1920×1080, 30 fps)
| # | Time | Scene | On screen | Motion / SFX |
|---|---|---|---|---|
| 1 | 0.0–3.0 | Hook | A macOS menu bar fills with menu bar icons one by one; big line: **"One menu bar app for every little thing?"** | Icons pop in on 8ths (soft ticks); at 2.5 s they collapse toward one point (whoosh) |
| 2 | 3.0–6.0 | Reveal | The Pocketknife icon lands big, wordmark **Pocketknife**, line **"Every little Mac tool. One icon."** | Icon scales in with overshoot on beat (chime) |
| 3 | 6.0–11.0 | Highlight 1 | Menu bar with one knife icon; cursor clicks it; the panel drops down: rail + Capture grid (Grab Text, Pin to Screen, Screen Ruler, Color Picker, Scan QR, Camera Mirror). Cursor clicks rail: Capture → CPU stat → Utilities. Side caption: **"Capture. Clean. Power. System."** | Clicks on beats; tab switches on beats |
| 4 | 11.0–15.0 | Highlight 2 | Cleaner card: Selected counts up to 38.67 GB; rows App Caches, Logs, Xcode DerivedData; JetBrains row shows "Review: holds IDE Local History" and stays unticked; cursor presses **Clean** → "Moved to the Trash". Caption: **"Clears caches. Flags what's risky."** | Count-up ticks, click, soft confirm |
| 5 | 15.0–20.0 | Outro | Terminal types `brew install --cask SambhavRijal/tap/pocketknife`; then knife icon + **Pocketknife** + **"Free · macOS 14+"** | Typing ticks, final chord ring-out |

Durations: 3 + 3 + 5 + 4 + 5 = 20 s.
