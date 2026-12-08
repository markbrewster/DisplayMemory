# DisplayMemory

A small macOS menu bar app that puts your windows back where they were when you plug in or unplug an external display.

macOS scatters windows every time the set of connected displays changes. DisplayMemory remembers, for each combination of displays, where every window was and how big it was, plus each display's resolution and arrangement, and restores all of it when that combination comes back.

## What it does

- **Window positions and sizes per setup.** "Laptop only", "laptop + desk monitor" and "laptop + meeting room TV" each have their own layout.
- **Resolution and arrangement per setup.** Each display's resolution, which side it sits on and which one holds the menu bar are restored before the windows are.
- **Never saves the scramble.** The saved layout is frozen the instant a display change, sleep or lid close begins, so the mess macOS makes is never recorded over the good layout.
- **Recognises windows by window number, not by title.** Browser windows whose titles change with the active tab still go back to the right place and size.
- **Other desktops (Spaces).** macOS only lets an app move windows on the desktop that is showing. Windows on other desktops are restored the moment you switch to them.
- **New windows take their app's last spot.** A window that did not exist last time goes where that app last had a window on this setup.
- **Windows with no history stay on their display.** A window opened while on another setup, whose app has no last spot here, stays on the physical display it was on instead of wherever macOS drops it.
- **Never across two displays.** A window left straddling two displays, after a restore or after you drop it there, is made to fill the display holding most of its width (like a maximised window, not full screen) within a few seconds.
- **Maximises on the display you move it to.** Drag a window to another display and it fills that display (like a maximised window, not full screen) as you let go.
- **Never off the edge.** A window hanging off the outer edge of a display is slid back on, and shrunk only if it is bigger than the display.
- **Chrome profiles.** Google Chrome, Chromium and Brave windows are remembered per browser profile.
- **Undo.** "Undo Last Restore" puts windows back where they were before the restore moved them.

## What it does not do

- No brightness or volume control, no virtual displays, no window tiling or snapping.
- It does not reopen closed apps or windows.
- Full-screen windows are left alone.

## Privacy

- Needs the **Accessibility** permission, which is what lets an app move other apps' windows.
- Window titles are read in memory only to work out a browser profile. They are never saved or logged.
- Everything it stores is in `~/Library/Application Support/DisplayMemory/` (`setups.json` and a log capped at 512 KB).
- No network access of any kind: no analytics, no update checks.

## Build and install

Requires macOS 14 or later and Xcode (or the Swift toolchain).

```bash
git clone https://github.com/markbrewster/DisplayMemory.git
```

```bash
cd DisplayMemory && ./Scripts/build-app.sh
```

This produces `build/DisplayMemory.app`. Move it to `/Applications`, open it, and grant Accessibility access when asked (System Settings > Privacy & Security > Accessibility). Then choose **Launch at Login** from its menu.

**Signing.** The build script signs with the first "Apple Development" certificate in your keychain, or with `CODESIGN_IDENTITY` if you set it. With a real certificate the Accessibility permission survives rebuilds. Without one the script falls back to an ad-hoc signature, and macOS will ask for the permission again after every rebuild.

Run the tests with:

```bash
swift test
```

## How it works

DisplayMemory is a three-state machine:

| State | When | What happens |
|---|---|---|
| Tracking | The setup is stable | Window positions and display settings are recorded every 2 seconds |
| Frozen | Displays are changing, or the Mac is asleep | Nothing is recorded |
| Restoring | Display events have been quiet for 2 seconds | Resolution and arrangement are applied, then windows are moved in several passes and verified |

- A setup is identified by the hardware UUIDs of its displays, so two different external monitors are told apart.
- Window positions are stored relative to their display, so a layout survives the display being re-arranged.
- If a display change follows within a second of the last recording, that recording is rolled back.
- If you change a resolution yourself while the displays stay the same, DisplayMemory adopts your change instead of reverting it.
- A display's mode is only changed when its resolution differs from the saved one, so a refresh rate that has since improved is never forced back down.

The code is split into `DisplayMemoryCore` (pure layout logic, unit tested) and `DisplayMemory` (Accessibility, CoreGraphics display configuration and the menu).

It uses one undocumented call, `_AXUIElementGetWindow`, to map an Accessibility window to its window number. It has been stable for many macOS releases and is used by several well-known window utilities. Moving windows across desktops is done with public APIs only.

## Troubleshooting

- **Nothing moves:** check the menu bar icon. A warning triangle means Accessibility access is missing.
- **A window went to the wrong place:** choose "Undo Last Restore", arrange things how you want, and it will be remembered from then on.
- **An app misbehaves when moved:** tick it under "Excluded Apps".
- **See what it decided:** "Show Log" reveals the log file.

## Licence

MIT. See [LICENSE](LICENSE).
