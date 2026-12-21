# Glint

A menu bar screenshot app for macOS 27. Press a shortcut, pick an area, a
window or the whole display, and the screenshot lands as a card in the
lower-left corner of the display your mouse is on. The card follows the mouse
to other displays until you save, copy, drag or close it.

## Using it

| Shortcut | Does |
| --- | --- |
| ⌃⇧4 | Capture an area (Space switches to window, Esc cancels) |
| ⌃⇧5 | Capture a window |
| ⌃⇧3 | Capture the display under the mouse |

Change them in Settings (menu bar icon › Settings…). To use ⌘⇧3/⌘⇧4, turn
off the macOS screenshot shortcuts in System Settings › Keyboard › Keyboard
Shortcuts first.

On the card: hover for **Copy** and **Save**, × to close, drag it into any
app or Finder, double-click to open in Preview, right-click for Save As and
Copy Without Background.

- **Background.** By default every screenshot sits on a heavily blurred copy
  of that display's wallpaper, with padding, rounded corners and a shadow.
  Toggle it from the menu bar or Settings; blur and padding are adjustable.
- **Saving.** Save goes to the Desktop unless you pick another folder.
- **Names.** Apple's on-device model (Foundation Models, with image input)
  names each file from the picture, the text Vision reads in it, and the app
  and window it came from. Nothing leaves the Mac. It takes about 4 seconds
  and starts at capture, so it's usually done by the time you click Save.
  Without Apple Intelligence it falls back to `Screenshot <date> at <time>`.

Glint needs Screen Recording permission (System Settings › Privacy &
Security › Screen & System Audio Recording). Grant it, then quit and reopen.

## Building

```
scripts/build-app.sh             # build/Glint.app
scripts/build-app.sh --install   # copy to /Applications and open
```

`swiftc`, no Xcode project. Signed with the Hope Church Developer ID when
the Mac has it, so the permission survives rebuilds. The icon is drawn by
`scripts/make-icon.swift` and packed by `scripts/make-icns.sh`.

## Releasing

```
scripts/release.sh             # signed, notarized dist/Glint-<version>.dmg
scripts/release.sh --publish   # and the GitHub release v<version>
```

Bump `CFBundleShortVersionString` and `CFBundleVersion` in
`Resources/Info.plist` first, and rewrite `RELEASE_NOTES.md` (the release
text; under 500 characters, since that's what the CMS keeps). The CMS
Downloads page (slug `glint`) checks this repo every 15 minutes and copies the
newest release's .dmg, so publishing is all a new version needs.

## How it works

| File | |
| --- | --- |
| `App.swift` | Menu bar item, shortcuts, Settings window, test hooks |
| `HotKeys.swift` | Global shortcuts via Carbon `RegisterEventHotKey` (no Accessibility permission) |
| `Capture.swift` | ScreenCaptureKit captures, window list, the capture flow |
| `Overlay.swift` | The area/window chooser, drawn over a frozen picture of each display |
| `Styler.swift` | Blurred wallpaper background |
| `Shot.swift` | One screenshot: PNG data, clipboard, saving, unique names |
| `Namer.swift` | On-device naming |
| `Preview.swift` | The cards and the stack that follows the mouse |
| `SettingsView.swift` | Settings |

Things worth knowing:

- **Wallpaper.** `NSWorkspace.desktopImageURL` is often stale for aerial and
  dynamic wallpapers (on this Mac it pointed at a deleted file). Glint
  captures the window macOS draws the wallpaper in (`Wallpaper`, owned by
  WindowManager, one per display) and falls back to the file, then to the
  screenshot itself.
- **Area and window captures are frozen.** Every display is captured when the
  shortcut is pressed and the chooser draws over that, so menus and video
  don't move. Window captures are taken live with a single-window filter, so
  covered windows come out whole, with transparent corners.
- **Glint's own windows** (cards, chooser) are excluded from every capture.
- **Following the mouse** is a 5 Hz poll of the mouse's display, paused while
  a card is being dragged.

## Testing without the keyboard

Run the binary directly (it inherits the terminal's Screen Recording
permission):

```
build/Glint.app/Contents/MacOS/Glint --test-display <dir>
build/Glint.app/Contents/MacOS/Glint --test-window <dir>
build/Glint.app/Contents/MacOS/Glint --test-area x,y,w,h <dir>
build/Glint.app/Contents/MacOS/Glint --test-overlay area|window
build/Glint.app/Contents/MacOS/Glint --test-settings
```

The capture tests show the card and also save the styled PNG into `<dir>`
under the model's name, printing how long naming took.
