# WindowSwitch 0.1 — prototype
Native Swift/AppKit window switcher. No dependencies, networking, screenshots, polling or updater. Command+Tab selects individual windows; Shift reverses; Escape cancels. Menu bar ⇥ provides permission retry and Quit. Windows are grouped by app, current app first; not global MRU. Long lists are paged. macOS Accessibility required; Input Monitoring may be required. Spaces, fullscreen, hidden windows and very rapid taps are not validated. The event tap may need to be re-enabled if slow apps delay AX calls. No automatic launch at login.

## Build on Mac
Install Xcode Command Line Tools if absent (`xcode-select --install`). Extract this archive, open Terminal in the folder, run `bash build.sh`. Open the resulting WindowSwitch.dmg, drag app to Applications and open it. Grant permissions in System Settings > Privacy & Security > Accessibility; then use menu bar Retry or relaunch. Locally ad-hoc signed, not notarized. Quit using menu bar to restore default Command+Tab.

## Validation
Swift syntax parse and shell syntax check performed on Linux only. macOS compilation, signing, packaging and runtime behavior have not been tested. Build may require corrections. No DMG is included.
