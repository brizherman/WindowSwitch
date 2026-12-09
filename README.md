# WindowSwitch
### Stop hunting for windows. Start commanding them.

**You bought a Mac to get work done — so why do you waste a hundred tiny moments a day digging for the right window?** Command+Tab drops you in the wrong Safari window. Your editor hides behind three others. You drag, resize, squint and drag again. It adds up to hours you'll never get back. WindowSwitch fixes it in one install: Command+Tab jumps to the *exact window* you want, every new window snaps into a clean Omarchy-style tiled layout with crisp margins, and your favorite apps open with a single keystroke. Native Swift. About 13 MB of memory. Zero CPU at rest. No internet, no telemetry, no subscription — ever.

**Here's the honest truth: every day you keep fighting your windows is a day of focus you're handing away for free.** The people who get the most done aren't working harder — they've simply removed the friction. Download it now, give it five minutes, and if your Mac doesn't feel faster and calmer, delete it and you've lost nothing. But I don't think you will.

*P.S. It's free and open source. Questions, ideas or bugs? Write me at brizherman@gmail.com.*

---

## What it does
- **Window switcher:** Command+Tab shows every window (two Safari windows = two entries, with titles). Shift goes back, Escape cancels.
- **Tile Windows:** automatic tiling with margins, like Omarchy.
- **App Shortcuts:** open or focus apps with right ⌘⌥ + a key.
- **Move Window to Desktop:** right ⌘⌥ + 1…5.
- **Desktops at launch:** opens your apps, each on its own desktop, when WindowSwitch starts.

Native Swift/AppKit. No dependencies, networking, screenshots, polling or updater. Menu bar ⇥ for settings, permissions and Quit (quitting restores the normal Command+Tab).

## Install
Requires macOS on Apple Silicon and Xcode Command Line Tools (`xcode-select --install`).
1. Clone this repo and run `bash build.sh` in the folder.
2. Open the resulting `WindowSwitch.dmg` and drag the app to Applications.
3. Open it and grant System Settings > Privacy & Security > Accessibility (Input Monitoring may also be needed). Then use the ⇥ menu Retry or relaunch.

The app is signed locally (ad hoc), not notarized.

## Move window to desktop
Right ⌘ + right ⌥ + 1…5 moves the focused window to that desktop (left ⌘⌥ + number is passed through to apps). If the desktop does not exist, WindowSwitch opens Mission Control, presses "+" and closes it.
- How: on first launch the app enables macOS "Switch to Desktop 1…5" as Option+1…5 (changeable in App Shortcuts…; Option+number then no longer types ¡ ™ £ ¢ ∞) (also usable by hand to jump between desktops) (applied with `activateSettings -u`, no logout). To move, it holds a synthetic click on an empty spot of the title bar, sends that shortcut and releases (same trick as dragging a window while switching desktops).
- Reads the desktop list with the private, read-only `CGSCopyManagedDisplaySpaces`; no SIP changes.
- Toggle in the ⇥ menu: Move Window to Desktop. Turning it off does not remove the macOS shortcuts (System Settings > Keyboard > Keyboard Shortcuts > Mission Control).
- Limits: not for full-screen windows; beeps if no safe title-bar spot is found; multiple displays untested.

## App shortcuts
⇥ menu > App Shortcuts… opens a window with two sections:
- **App Shortcuts** (editable): app, shortcut and what to do if it is already open (Bring to Front, or New Window, which sends ⌘N). Add App… / Remove; click a shortcut and press new keys (Esc cancels, Delete clears). Defaults (all New Window): left ⌘ + Return Ghostty, right ⌘⌥ + B Chrome, N VS Code, O Obsidian, F Finder.
- **Window Shortcuts** (editable modifiers, fixed key): Switch Windows (⌘ + Tab), Move Window to Desktop (right ⌘⌥ + 1–5), Go to Desktop (⌥ + 1–5, written to macOS Switch to Desktop and used internally by Move). Move and Go to Desktop must differ. Restore Defaults resets them. Recording ⌘Tab itself is caught by macOS; use Restore Defaults to get it back.
- Left/right ⌘ and ⌥ are told apart, so right ⌘⌥ B opens Chrome while left ⌘⌥ B still reaches the frontmost app.
- When recording, it warns if the combination is already used by: another row, WindowSwitch itself, macOS system shortcuts, another app's global hotkey (Carbon exclusive registration test) or a menu item of a running app (Accessibility). Shortcuts of closed apps or ones not shown in menus cannot be detected.
- Note: "New Window (⌘N)" is a new file/note in some apps (VS Code uses ⇧⌘N for a new window).
- Bring to Front with the app's windows only on another desktop (1–5): WindowSwitch finds that desktop (private, read-only `CGSCopySpacesForWindows`), jumps there for an instant, grabs the window and comes back with it to the current desktop.
- Recording goes through the event tap, so combinations macOS would normally catch (⌘Tab, ⌃ + number) can be recorded; the button shows the held modifiers live. Recording stops if the window loses focus.

## Tile Windows
Omarchy-style automatic tiling, on by default (⇥ menu > Tile Windows to turn it off).
- Two columns: the left one gets half the windows (rounded down), the right one the rest. 1 fills the screen; 2 side by side; 3 = 1 left + 2 right; 4 = 2 + 2; 5 = 2 + 3. New windows go to the end (bottom right).
- Retile Now: ⇥ menu or right ⌘⌥ + T (editable in Window Shortcuts) re-tiles the current desktop at once, e.g. after windows got moved or overlapped. Margin on all four edges and between windows: ⇥ menu > Tile Margin (0, 5 or 10 pt; default 10), applied at once.
- With the Dock set to hide automatically, the whole screen below the menu bar is used (macOS sometimes keeps reserving the Dock's space).
- Only the current desktop. Only standard resizable windows: dialogs, sheets, full-screen, minimized and hidden windows are left alone.
- No polling: it reacts to macOS notifications (window created/closed/minimized, app launched/quit/hidden, desktop or display change).
- Uses the private, read-only `_AXUIElementGetWindow` to match Accessibility windows with on-screen windows.
- Minimum sizes: if a window refuses its slot (e.g. WhatsApp won't go narrower than ~800 pt), WindowSwitch remembers that size and re-tiles once: its column gets wider or taller and the others shrink. If the minimums can't all fit, windows stay on screen with the least overlap.
- Limits: a window moved by hand is re-tiled on the next event; the first tiling of a window with a minimum size may jump briefly; multiple displays untested.

## Desktops at launch
⇥ menu > App Shortcuts… > **Desktops**: one app per desktop (up to 5). Add Desktop…, Change…, Remove. Defaults: 1 Ghostty running `herdr`, 2 WhatsApp, 3 Google Chrome, 4 Microsoft Outlook.
- When WindowSwitch starts (login, restart or opening it by hand), it waits 3 s, creates missing desktops (Mission Control opens briefly), goes to each desktop, opens its app and waits for its window, then returns to desktop 1. Don't touch the keyboard or mouse meanwhile.
- Only apps that are **not already running** are opened, so reopening WindowSwitch never duplicates windows. A running app is not moved.
- Apps that aren't installed are skipped. Command works only for Ghostty (passed as `-e`); the command is looked up in /opt/homebrew/bin, /usr/local/bin, ~/.local/bin and ~/.cargo/bin.
- **Keep Desktops in Order** (on by default) turns off macOS "Automatically rearrange Spaces based on most recent use" (`com.apple.dock mru-spaces`), so desktop 2 stays desktop 2. Changing it restarts the Dock once; unchecking turns the macOS setting back on.
- Uses the Go to Desktop shortcut and needs Accessibility. Main display only. Turn off with the Set Up Desktops at Launch checkbox.

## Arrange Desktops
⇥ menu > Arrange Desktops, or right ⌘⌥ + D (editable in Window Shortcuts). Moves every window to its app's desktop from the Desktops list (all windows of that app). Windows of other apps go to **Other Apps** (default Desktop 5; Leave Alone to skip them). Missing desktops are created.
- **Arrange at Launch** (on by default) runs it after Set Up Desktops when WindowSwitch starts, then returns to desktop 1.
- One window at a time with the Move Window trick (~1.5 s each): the screen jumps between desktops; don't touch anything. Esc stops.
- Skips minimized, hidden and full-screen windows. Main display, desktops 1–5 only.
- After creating desktops it waits until Mission Control has really closed before moving windows.
- Each step is logged: `log show --last 10m --predicate 'subsystem == "local.windowswitch"'`.
