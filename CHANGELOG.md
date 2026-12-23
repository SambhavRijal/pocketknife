# Changelog

Each section becomes the GitHub release notes for its version, which Pocketknife shows in its
update window. Write for people using the app. Headings (`###`) and `- ` bullets are rendered.

## 0.4.0

### Smoother everywhere
- The menu, Settings and every built-in tool now move the way the Dynamic Island does. The menu grows and shrinks softly when you change tabs, and its top edge stays still under the icon.
- Pages, selections and cards that open glide into place, and buttons give a little when you press them. With Reduce Motion on, all of this becomes a simple fade.
- The Tool Store has matching updates for Radial Menu, Quick Panel and Keyboard Sounds. Radial Menu now stays on your pointer at the edges of the screen, so the button you see is the button you get.

### Tidier spacing
- Cards no longer shift sideways when a mouse is connected and the menu has to scroll.
- Icons, labels, switches and cards line up across the menu and Settings, and the lines between rows show on every display.
- The weather icon, tool titles and unavailable buttons are easier to see in light mode.

### Fixes
- When Settings opens on a page further down the list, the sidebar now scrolls to it.
- The open menu stays where it is if you start using another display.

## 0.3.1

### Fixes
- Checking for updates no longer fails with "GitHub returned HTTP 403" when GitHub is limiting requests from your network. Pocketknife now reads the latest release from GitHub's regular pages instead.

## 0.3.0

### New in the Tool Store: Dynamic Island
- Turns the notch into a live island: Now Playing with artwork, waveform and controls; island-style volume and brightness (external monitors too); charging and low battery; AirPods connecting with their battery; timers and Pomodoro; microphone and camera dots; a heads-up before meetings with a Join button; downloads; and a shelf you can drop files on.
- Every feature can be switched off, tuned and reordered in Settings ▸ Dynamic Island, with presets, a live preview and Try It buttons. Anything switched off isn't running at all.
- On Macs without a notch and on external displays it's a floating pill. It stays out of screenshots and screen sharing unless you want it there.

### Improvements
- Pocketknife can now ask for Bluetooth and Calendar access, which the Dynamic Island uses for AirPods battery and meeting reminders.

## 0.2.0

### New: Tool Store
- Browse, install, update and remove extra tools right inside Pocketknife. Open it from the bag icon at the bottom of the menu's side rail, or Settings ▸ Tool Store.
- Each tool has its own page with a description, features, what's new, the permissions it needs and what it adds to Pocketknife.
- Tools install and appear instantly, no restart needed. Every download is checked against the store's checksum and Pocketknife's own signature before it loads.

### Now in the Tool Store
- **Keyboard Sounds** (new): mechanical switch sounds on every keystroke, with 11 recorded switches, pitch, a 4-band EQ, room reverb, per-key voices and typing dynamics. Off until you turn it on.
- **Radial Menu** and **Quick Panel** have moved to the Tool Store. If you used them, install them from the store and your slots, favourites and shortcuts come straight back.

### Improvements
- Scroll Reverser can now reverse the trackpad swipe between desktops and full-screen apps (Settings ▸ Scroll Reverser ▸ Gestures).
- Pocketknife's internals were reorganised so new tools can ship without a full app update.
