# WindowSwitch 0.1 — prototype
Native Swift/AppKit window switcher. No dependencies, networking, screenshots, polling or updater. Command+Tab selects individual windows; Shift reverses; Escape cancels. Menu bar ⇥ provides permission retry and Quit. Windows are grouped by app, current app first; not global MRU. Long lists are paged. macOS Accessibility required; Input Monitoring may be required. Spaces, fullscreen, hidden windows and very rapid taps are not validated. The event tap may need to be re-enabled if slow apps delay AX calls. No automatic launch at login.

## Build on Mac
Install Xcode Command Line Tools if absent (`xcode-select --install`). Extract this archive, open Terminal in the folder, run `bash build.sh`. Open the resulting WindowSwitch.dmg, drag app to Applications and open it. Grant permissions in System Settings > Privacy & Security > Accessibility; then use menu bar Retry or relaunch. Locally ad-hoc signed, not notarized. Quit using menu bar to restore default Command+Tab.

## Validation
Swift syntax parse and shell syntax check performed on Linux only. macOS compilation, signing, packaging and runtime behavior have not been tested. Build may require corrections. No DMG is included.

## Move window to desktop
Right ⌘ + right ⌥ + 1…5 moves the focused window to that desktop (left ⌘⌥ + number is passed through to apps). If the desktop does not exist, WindowSwitch opens Mission Control, presses "+" and closes it.
- How: on first launch the app enables macOS "Switch to Desktop 1…5" as Control+1…5 (also usable by hand to jump between desktops) (applied with `activateSettings -u`, no logout). To move, it holds a synthetic click on an empty spot of the title bar, sends that shortcut and releases (same trick as dragging a window while switching desktops).
- Reads the desktop list with the private, read-only `CGSCopyManagedDisplaySpaces`; no SIP changes.
- Toggle in the ⇥ menu: Move Window to Desktop. Turning it off does not remove the macOS shortcuts (System Settings > Keyboard > Keyboard Shortcuts > Mission Control).
- Limits: not for full-screen windows; beeps if no safe title-bar spot is found; multiple displays untested.

## App shortcuts
⇥ menu > App Shortcuts… opens a window with two sections:
- **App Shortcuts** (editable): app, shortcut and what to do if it is already open (Bring to Front, or New Window, which sends ⌘N). Add App… / Remove; click a shortcut and press new keys (Esc cancels, Delete clears). Defaults: right ⌘⌥ + Return Ghostty (new window), B Chrome, N VS Code, O Obsidian, F Finder.
- **Window Shortcuts** (editable modifiers, fixed key): Switch Windows (⌘ + Tab), Move Window to Desktop (right ⌘⌥ + 1–5), Go to Desktop (⌃ + 1–5, written to macOS Switch to Desktop and used internally by Move). Move and Go to Desktop must differ. Restore Defaults resets them. Recording ⌘Tab itself is caught by macOS; use Restore Defaults to get it back.
- Left/right ⌘ and ⌥ are told apart, so right ⌘⌥ B opens Chrome while left ⌘⌥ B still reaches the frontmost app.
- When recording, it warns if the combination is already used by: another row, WindowSwitch itself, macOS system shortcuts, another app's global hotkey (Carbon exclusive registration test) or a menu item of a running app (Accessibility). Shortcuts of closed apps or ones not shown in menus cannot be detected.
- Note: "New Window (⌘N)" is a new file/note in some apps (VS Code uses ⇧⌘N for a new window).
- Bring to Front with the app's windows only on another desktop (1–5): WindowSwitch finds that desktop (private, read-only `CGSCopySpacesForWindows`), jumps there for an instant, grabs the window and comes back with it to the current desktop.
- Recording goes through the event tap, so combinations macOS would normally catch (⌘Tab, ⌃ + number) can be recorded; the button shows the held modifiers live. Recording stops if the window loses focus.

## Tile Windows
Omarchy-style automatic tiling, on by default (⇥ menu > Tile Windows to turn it off).
- 1 window fills the screen; 2 go side by side; with 3+, the first stays on the left and the rest stack on the right. New windows go to the right. 10 pt margin on all four edges and between windows.
- Only the current desktop. Only standard resizable windows: dialogs, sheets, full-screen, minimized and hidden windows are left alone.
- No polling: it reacts to macOS notifications (window created/closed/minimized, app launched/quit/hidden, desktop or display change).
- Uses the private, read-only `_AXUIElementGetWindow` to match Accessibility windows with on-screen windows.
- Limits: a window moved by hand is re-tiled on the next event; apps with a minimum size may overlap when many windows are open; multiple displays untested.
