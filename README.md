# Tightbeam Tuner

Tuner has desktop and native iOS/iPadOS apps. The mobile project is in [`ios/`](ios/).

Tightbeam Tuner is a Quickshell desktop app for browsing an agent tree and opening the existing Tightbeam Chat in the same window. It uses a normal floating window, so it works under both Omarchy and Scottland.

## What it does

- Lists active agents by display name under their current parent. Parent rows can collapse their descendants.
- Opens the selected agent's existing Chat page in the right pane.
- Opens links from Chat in the system browser.
- Opens connection settings as a modal with `Ctrl+,`; a new installation opens there automatically.
- Reloads the current Chat page with `Ctrl+R`.
- Resizes or hides the sidebar. The button at the upper left of the chat pane toggles it.
- Filters the sidebar by agent name. Matches inside collapsed branches remain visible with their ancestors.
- Filters the sidebar by one or more archetypes. The Spotlight picker searches every active agent and matches all query words in any order.
- Opens each window with an empty selection and a focused Spotlight picker. Every window has its own selection and UI state.
- Remembers the last chosen text size for later windows and launches. Open windows keep their own size. The embedded Chat page uses WebEngine zoom.
- Follows the desktop's light or dark appearance for its sidebar, picker, and connection settings, including changes while the app is open.
- Uses the Nordic palette shared with Tightbeam Chat and Harklight: linen off-white and off-black neutrals with a moss accent, on desktop and iOS.

| Shortcut | Action |
| --- | --- |
| `Ctrl+N` | Open an independent Tuner window with the picker focused |
| `Ctrl+Space` | Open the Spotlight picker |
| `Ctrl+/` | Open the sidebar and focus its name filter |
| `Ctrl+\` | Toggle the sidebar |
| `Ctrl+=` | Increase sidebar, picker, and Chat size |
| `Ctrl+-` | Decrease sidebar, picker, and Chat size |
| `Ctrl+,` | Open or close connection settings |
| `Ctrl+R` | Reload the current Chat page |

## Requirements

- Quickshell 0.3.1 with Qt WebEngine initialization support. Stock Quickshell 0.3.1 crashes when `WebEngineView` is instantiated. This repo includes `patches/quickshell-0.3.1-webengine.patch`, which links Qt WebEngine Quick, initializes it before the GUI application, and supplies the program name Qt WebEngine needs. [Upstream WebView work](https://github.com/quickshell-mirror/quickshell/pull/351) is still open.
- Qt 6 WebEngine QML module, Python 3, and an authorized Tightbeam CLI installation.
- Network access to the existing private Tightbeam Chat service and the selected gateway.

## Configure

On first launch, Tuner opens Connection settings. Open them again with `Ctrl+,`.

- Enter the origin of a provisioned Chat service. If the gateway URL or Tightbeam user is blank when you save, Tuner fills it from the server's published defaults when available. **Find from Chat** previews those values; otherwise enter them manually.
- Enter where the Tightbeam CLI is installed, such as `tightbeam` if it is on `PATH` or `/path/to/tightbeam`. Enter the user whose agents you want to browse. If the CLI runs on another host, use a prefix such as `ssh host /path/to/tightbeam`. Tuner splits this prefix into arguments, appends `list --as-user <user>`, and runs it without a shell.
- Choose **Save and connect**. Tuner reads the roster before opening the agent picker. Connection errors remain visible in settings.

Chat currently opens one selected conversation and does not publish a browsable agent roster. Tuner uses the configured CLI for agent names, archetypes, and parent relationships. Set up CLI access separately. Do not enter passwords or tokens in Tuner.

Settings are saved with mode `0600` at `$XDG_CONFIG_HOME/tightbeam-tuner/config.json` (normally `~/.config/tightbeam-tuner/config.json`). `config.example.json` shows the file format, and `TIGHTBEAM_TUNER_CONFIG` can select another path. Tuner passes the exact session key in Chat's `gateway` and `session` query parameters; Chat handles its own server-side connection.

The last chosen text size is saved in `$XDG_STATE_HOME/tightbeam-tuner/preferences.json` (normally `~/.local/state/tightbeam-tuner/preferences.json`). New windows read it when they open.

Run `quickshell -p /path/to/tightbeam-tuner` with the WebView-enabled Quickshell binary. The roster refreshes every 30 seconds.

To build the compatible binary without replacing your desktop's Quickshell installation, check out the Quickshell `v0.3.1` tag in a separate directory, apply the included patch with `git apply`, and build it with CMake and Ninja. The build requires Qt WebEngine Quick and Quickshell's normal build dependencies. Run the resulting `build/src/quickshell` binary with `-p /path/to/tightbeam-tuner`.

## Development

`scripts/roster.py` is the small CLI adapter. It reads active sessions, names, archetypes and parent keys, then constructs Chat URLs. The Quickshell interface is in `shell.qml` and `TunerWindow.qml`.

If a roster includes unreadable rows or malformed optional parent or archetype values, Tuner keeps the usable active agents and shows an incomplete-roster count in the picker and sidebar. Inactive agents do not contribute to that count.

## iPhone and iPad

When Chat accepts images, choose **+**, then **Paste** to add a photo from the system clipboard to the message field. Text paste continues to work in the field, and Photo Library remains available from the same menu.

When Chat accepts files, **+** also offers **Files**, which picks one or more files of any type from the Files app. Tuner also appears in other apps' share sheets for files; a shared file joins the message field of the chat on screen, or of the next chat chosen. Files wait above the field and are sent as their original bytes with **Send**. Tuner sets no file type or size limit of its own; Chat and the Gateway decide what is delivered. When Chat can ask the Gateway ahead of time, a waiting file the Gateway says it won't deliver gets a red warning badge and a note saying it won't reach the agent, with the Gateway's reason; remove it with its **x** or keep it. **Send** still posts the message straight away, and Chat shows that file as not delivered. The **+** button is always shown and is greyed out when Chat accepts neither photos nor files.

Open `ios/TightbeamTuner.xcodeproj` in Xcode 27.1 or later. The bundle identifier is `co.clicketyclacks.tightbeam-tuner`. The project can also be regenerated from `ios/project.yml` with XcodeGen. It targets iOS 26 or later, for the system Liquid Glass controls, and uses the iOS 27.1 SDK's adaptive navigation on iPhone Duo. The layout responds to available space as the device folds or resizes, with no device-specific dimensions or orientation checks. It also runs on iPad. Appearance follows the system by default; Settings can choose light or dark explicitly.

On first launch, enter:

- The HTTPS Chat server and its HTTP or HTTPS gateway origin. **Find gateway from Chat** reads the server's published default when available.
- The SSH host, port, login, Tightbeam CLI path, and Tightbeam user. Tuner runs `<path> list --as-user <user>` over SSH to obtain the agent tree.
- The server's public `ssh-ed25519` host key. Tuner pins this key and rejects a different one. Obtain and verify it with the server administrator before pasting it.

Tuner creates an Ed25519 client key in the device Keychain. Copy its public key from Settings and authorize it for the SSH login on the server. The private key stays on the device. The app does not ask for an SSH password. The SSH login must be able to run the configured Tightbeam CLI without an interactive prompt. Tuner uses the agent list when the command exits 0 and prints one, even if the login shell also writes warnings; otherwise it shows the command's error output under Could not load agents.

The mobile sidebar has a Replies section above Recent. It lists unread replies newest first and also shows each accepted prompt that is still waiting, with the existing spinner. A waiting row remains visible while its chat is open and clears when a reply arrives; a reply received while another chat is open remains unread. Failed sends clear waiting without creating an unread reply. Opening an agent's chat clears its unread reply from Replies on this device, even after a relaunch. It returns only when Tuner receives a newer reply while its chat is off screen on this device. It reads from the gateway without signing in. When the agent list is hidden, use the standard system control to show it again; the control does not show a Replies count. Recent lists the most recently selected active agents (ten by default; Settings sets the number, from none to 50) above the parent/child agent tree. Swipe a Recent row to reveal X and remove it from this device; opening its chat again adds it back. Each agent shows a caption under its name: the logo of the company that makes its current harness, then its archetype, model and effort. Parents start expanded and can be collapsed; native sidebar search filters all sections by name, and a toolbar menu filters them by archetype. When filtering by text, results scroll far enough for the last one to stay above Filter agents and remain tappable with the keyboard open or closed. Replies, Recent, and Agents are native collapsible sections with Nordic count pills after each title, and Tuner remembers each section's expanded state. Counts follow the text and archetype filters and do not change when a section or agent branch is collapsed. With no filter, Agents counts every agent; with a filter, it counts matching agents and leaves out grey parent rows shown only for context. Replies and Recent count matching agents in their respective lists. Selecting an agent opens the existing Chat UI in an embedded WebKit view and closes the sidebar in compact layouts. The conversation fills the chat screen from top to bottom and scrolls under the floating toolbar and message field; side safe areas stay clear. SwiftUI's split view provides sidebar navigation, and Reload Chat is a standard detail toolbar item. When you return to Tuner, the agent list returns to its open, closed, or floating position; active rotation keeps its existing behavior. When the agent list floats over the chat, as in portrait, choosing an agent closes it, and opening it puts the keyboard away. Once Chat hands its composer to Tuner, the native message field shows Chat's connection dot at its left; tap it for connection details, including the agent's current harness, model and effort from the agent list. Green means connected, yellow means reconnecting, and red means disconnected. When it is red, or has been yellow for 9 seconds, choose Connect to reconnect in place while keeping the conversation and reading position; Tuner also retries on its own then, at growing intervals. The send button sits concentric with the field's rounded right end. Send is grey when the field is empty, Chat is unavailable, or a message is still on its way to Chat; a live-feed reconnect alone does not disable Send. Once Chat accepts a message you can send the next one without waiting for delivery; a message that does not send comes back to the field to retry. Swiping right from the left edge opens the agent list, even if Chat has navigated within its web history. Swiping down on the conversation hides the keyboard; tapping the conversation or Latest messages leaves it up. Chat keeps a conversation at the bottom as the keyboard or the message field changes the room it has, and the conversation slides with the keyboard as it opens and closes. The message field sits in the system's bottom safe area, a small gap above the keyboard when it is up. If iOS discards the chat page while Tuner is in the background, Tuner reloads it on return. An unsent message is kept per agent, through reloads, quitting Tuner, and iOS ending it in the background. Links open in the system browser. Pull to refresh the roster. There is no Spotlight picker on mobile.

After an update, a What's New sheet lists what changed since the last build the device opened, once; Settings keeps every release's notes under Release Notes. Each release adds an entry at the top of `ios/TightbeamTuner/ReleaseNotes.swift`, numbered with the build it ships as. An entry numbered past the installed build stays hidden until that build arrives.

## Apple Vision Pro

The `TightbeamTunerVision` target in the same Xcode project builds Tuner for Apple Vision Pro (visionOS 26 or later) with the same bundle identifier, so App Store Connect treats it as the Vision Pro version of the same app. It shares the iPhone and iPad sources for settings, the agent list data, Replies and the embedded Chat with its native message field.

The main window is a search field over Replies only: agents with an accepted prompt still waiting, or an unread reply. An agent whose chat window is open stays in Replies. Choosing an agent opens its own chat window; a second choice of the same agent brings that window forward. Above each chat window, with no panel behind it, floats its title: the agent's name with the harness maker's logo, archetype and model, as in the iPhone agent list but twice the size. The title starts and ends where the window's straight top edge does, inset from each side by the window's corner radius. Beside the title, **Show Agents** brings the list back and a reload button reloads the chat. A reply stays unread until you use its chat window, not merely when the window appears.

**Immersive** opens a mixed Immersive Space that starts in the room. The Digital Crown brings in the Environment chosen on the headset. In Immersive the agent list becomes a small floating search field outlined in white, with a button beside it that leaves Immersive; matching agents float above it while you type, the best match nearest the field. Hold either hand open with the palm toward your face to see the arm list beside it: Replies and Recent, up to five each, in white text with each agent's archetype, harness, model and thinking level. Look at a row and pinch, even with the hand holding the list, to open that agent; the list stays while your middle, ring and little fingers stay out. The search field stays with your head on a spring, swinging after you instead of shaking with every quick head movement, and can be dragged to a new spot relative to you, where it stays across visits to Immersive and relaunches; the arm list follows your hand the same way, a little more tightly. Settings has a loose-to-tight slider for the search field, the off-screen indicators and the arm list. Chat windows can be placed one by one, with the latest in front and the others fanned to the sides. Two closed fists grip opposite sides of a small imaginary turntable: turning them together about the point between them turns every window around you by the same angle, and spreading them apart pushes every window away while bringing them together pulls the windows closer, in proportion. Letting go while turning lets the windows coast on and slow to a stop, like a flicked scroll view; grabbing again catches them. Open a hand and grab again to keep turning. Rotate buttons appear when hand tracking is unavailable or declined. A Metal flame halo around each window catches fire from the bottom edge when its agent starts working, is yellow while it works and fades to green when it replies; using the window clears green, and sending turns it yellow. Windows outside your view show their agent's name and flame on a small pointer flag at the left or right side of view, its point aimed toward the window, following your head on a spring like the search field; tapping one swings that window in front of you. The flags stack up and down their side clear of each other, draw over windows farther away than they are, and move aside only for a window nearer to you than they are. The search field and the flags stay level with the floor when you tilt your head to one side. Fisting: close one hand into a fist and the flags gather in a ring around it, each on its own side of the fist, like a pie menu: look at one and pinch to swing its window in front of you. They return to the sides when the fist opens. Two fists are still the turntable. Leaving Immersive returns the windows to the Shared Space.

In the Immersive Space each chat window has the standard window controls under it: a flat bar to drag it by, a round close button to the bar's left and a round reload button to its right. Dragging either bottom corner resizes the window, and the chat reflows to the new size. The same floating title sits above each window. A window raised or lowered tilts to face you, as well as turning toward you, while it moves and at rest. Tuner remembers where each agent's window was and how big it was, after drags, resizes and turntable moves, and puts it back there the next time you enter Immersive, also after Tuner restarts; windows it has no record of are arranged as before. The message field's status dot and add button open their popovers in the window itself, since the Immersive Space presents no popovers; its choices are enabled as in the menu, Photo Library shows the system photo picker inside that popover, and Files opens the system file picker as its own window.

Typing a web address in either search field, the main window's or the immersive one, offers **Open in Browser** instead of agent matches, and Return opens it: a URL starting with `https://` or `http://` as typed, or a bare domain such as `example.com/path` over HTTPS. Anything else still searches agents. Each address opens its own browser window, beside the agent list in the Shared Space, with back, forward, reload, the page address and **Open in Safari**. Passkeys and saved passwords sign in through Safari: visionOS offers them for arbitrary sites only in Safari, not in web pages inside other apps.

In the Immersive Space a browser window is a panel among the chat windows and moves exactly like them: it opens in front of you like a new chat, has the same bar, close and reload under it and resize corners, turns and coasts with the two-fist turntable, moves with push and pull, and tilts to face you. Above it floats the page's title with the site's name; it has no flame halo, since no agent works in it. Tuner remembers where a browser window was and how big it was by the address it was opened with, so the next window opened with that address goes back there, in a later visit and after Tuner restarts. Browser windows open when you enter or leave Immersive move between the two with the same page, history and typing. The Immersive Space shows no menus, so in a panel the page's own pop-up menus and pickers do not open, and selecting text or holding in a field offers no Copy or Paste menu; the panel's bar has **Copy**, for the selected text, and **Paste**, into the field being typed in. **Open in Safari** in a panel opens Safari, which ends Immersive.

Text in chat conversations and browser pages can be selected and copied while the message field is typing, and pasted into the message field or a page.
