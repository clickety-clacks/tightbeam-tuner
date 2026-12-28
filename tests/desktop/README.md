# Desktop picker journey

Run `tests/desktop/run-journey` on a Linux test runner with the WebEngine-enabled
Quickshell 0.3.1 described in the [project requirements](../../README.md#requirements),
Qt 6 WebEngine and the Qt XCB platform plugin, Python 3, dbus-run-session,
xvfb-run, Xvfb, xauth and xdotool. Set `QUICKSHELL_BIN` to an absolute path
when the patched binary is installed outside PATH.

The runner starts the repository's shell on a private X display and D-Bus
session with disposable settings. It filters two fixture agents by typing in
the picker, selects the match with Return, and checks both the visible window
title and a JavaScript callback from the selected agent's loopback Chat page.
The roster command and Chat endpoint are local fixtures.

A passing run exits zero and prints one JSON object to stdout with
`component=desktop`, `journey=picker-opens-chat` and `status=passed`.
Startup failures, missing dependencies and unmet assertions exit nonzero.
Application and driver diagnostics go to stderr.
