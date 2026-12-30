# Porthole: design

Porthole shares single windows (or a whole screen) from one Mac, the host, to viewers: another Mac running Porthole, or a browser.

## Parts

One Swift package, built with `swift build`:

| Target | What it is |
|---|---|
| `PortholeCore` | Pure logic with no UI: messages, pairing, trust, routes, share links, input mapping, the watchdog's rules. Everything here is unit tested. |
| `PortholeApp` | `Porthole.app` (executable `porthole-host`). The viewer and the host run in one process; hosting is behind **Share this Mac**. |
| `PortholeCLI` | The `porthole` command: diagnostics, logs, share links, and hand-offs to the app. |
| `PortholeTile` | A tiny helper app per open portal, so each shared window has its own Dock icon and Cmd-Tab entry. |
| `VirtualDisplayBridge` | Objective-C declarations for the virtual display used on headless Macs. |
| `PortholeSelfTest` | The test runner (`scripts/test.sh`). |
| `PortholeProbe` | A headless viewer for manual end-to-end checks. |

`web/` holds the browser viewer: `index.html`, `porthole-core.js` (logic shared with its tests) and the LiveKit browser client. `web/dev` is a fake Mac for trying the page on any computer; it is not in the app.

## Host

- **Capture.** ScreenCaptureKit captures each shared window on its own stream, at native pixel size up to 3840 by 2400. Frames are published as a LiveKit video track named after the window ID, HEVC for Macs with an H.264 backup for browsers. If encoding gets too slow the capture scale steps down and recovers later.
- **Stage.** Windows a viewer opens are moved to a virtual display (the Stage) sized to the viewer's screen, so they can be any size and stay out of the way. When a viewer opens the whole screen of a Mac with no screen, the Stage stands in for it. It is released ten minutes after the last window closes. Windows get their old place and size back when they are no longer shared, and when Porthole quits, also if they were only resized. A full-screen window normally leaves full screen before it is shared, and Porthole does not put it back into full screen.
- **Input.** Keys, text, clicks and scrolling arrive as small JSON messages on a LiveKit data channel and are posted as system events. Mouse points are clamped to the window. Keys and buttons a viewer still holds are released when it leaves. Resizing uses Accessibility.
- **Sound and clipboard.** Sound from the shared apps is mixed into one audio track. Text on the clipboard is synced both ways between Macs, up to 1 MB, skipping items that a password manager marks as private. In a browser on a plain HTTP page, text from the Mac needs a click on **Copy here**, because browsers allow writing to the clipboard there only after a click. Share-link guests are never sent the clipboard.
- **Whole Mac.** A display can be shared like a window, by default after the host has asked its user, with an optional privacy curtain that hides the physical screens and blocks local input.
- **Servers.** The app runs a small HTTP server on port 7878 that serves the browser page, hands out room tokens and answers pairing, and a bundled `livekit-server`. The page comes with a Content-Security-Policy: other sites can't put it in a frame, and it loads scripts and pictures only from the Mac itself. The LiveKit server uses port 7880 for signalling and the two ports after it for media: 7881 over TCP and 7882 over UDP. `httpPort` and `livekitPort` in `config.json` change them. A file with a port that cannot work is set aside as `config.json.bad`, and a new one is written with a new browser password.
- **Watchdog.** A launch agent inside the app, registered with ServiceManagement while the Mac is shared, runs the same binary in watchdog mode. It reads a heartbeat file and relaunches the app after a crash or a hang, but not after a normal quit.

The app starts in the menu bar (`LSUIElement`). While the Mac is shared it has a Dock icon only while one of its windows is open; while the Mac is not shared it always has one.

## Viewer

- **Finding hosts.** Bonjour (`_porthole._tcp`) on the local network, and `tailscale status` across networks. For a paired host the viewer tries the same-network address first and falls back to the saved or Tailscale address. Names are looked up first, and every address found has to prove itself (see Trust). Addresses that a router forwards are not supported.
- **Portals.** Each opened window is an `NSWindow` showing the video track. Local events become input messages. Dialogs and panels of the shared app open as their own small portals. A browser shows them as separate pictures over the window's picture.
- **Reconnecting.** A lost connection is retried with a growing delay, and open portals come back by themselves.

## Trust

- **Pairing.** The host shows a 6-digit code for two minutes. Viewer and host run a password-authenticated key exchange (SPEKE over P-256) keyed by the code and the viewer's device ID, so the code never crosses the network and each try tests one code. The host then sends a random device secret sealed under the exchanged key. The host keeps only a hash of it; the viewer keeps it in the Keychain. Proofs are keyed by that hash, so the host's `paired.json` is as sensitive as the secret and is private to the user.
- **Proving the address.** The viewer asks `/hello` with a nonce and checks an HMAC that covers the host's ID and the address it called. The host answers with a valid HMAC only if that is the address the request arrived on, so another machine cannot use the host's answer for an address of its own. An unknown device gets an answer that looks the same but does not verify. The only address that skips this step is a saved Tailscale IP address, and only while the viewer's Mac has a Tailscale address itself; there the sealed answer below does the same job. When Tailscale stops during a session, the viewer notices within about a second, leaves the connection and asks for proof again, but a reconnect attempt of the LiveKit client can start before that.
- **Tokens.** To connect, a paired viewer sends its device ID, a fresh nonce and an HMAC keyed by the secret's hash. The host answers with the LiveKit URL and a ten-minute room token, sealed under a key derived from the same hash and nonce. The URL names the address the request arrived on. The viewer refuses an answer it cannot open, and one that names another address than the one it called. For a paired address it uses the pairing or nothing, never a saved browser password. A pairing with a Porthole ID that is already paired replaces the old one only after the user agrees.
- **Identities.** The host puts the viewer's kind into its LiveKit identity: a guest with its link, a password viewer, or a device with its ID. Every identity has a random part that the host picks, so a guest who reloads the page is a new guest. It accepts a message, a clipboard text or a video request only from an identity it could have made itself, and for a device only while that device is paired. Anything else is refused.
- **Browser password.** Browsers use the host password from the menu, and Porthole itself can use it instead of pairing. The page keeps it for its tab. Links in the window list name only the window: a tab opened from the list gets the password from a connected tab of the same browser, over a channel that only pages from the same address can use. A tab opened in any other way asks for it. The answer is not sealed, so these connections cannot be proven. After ten wrong guesses an address has to wait a minute, and the wait doubles with every further ten, up to a day. The count is per full address, for IPv6 too, so a neighbour cannot lock anyone else out. The list has a fixed size and drops its oldest entry when it is full.
- **Share links.** A link carries a random token; the host stores only its hash. A link to one window is tied to the login session and to the app that owned the window, because window numbers are used again after a restart. A guest of a one-window link gets LiveKit track permissions for that window and its family alone. ScreenCaptureKit has no sound per window, only per app, so such a guest gets no sound unless the link was made for it, and then only while no other window is shared. A guest of a picker link gets every shared window but never a whole screen, and the sound.
- **A window's family.** For a guest, these belong to the shared window: its sheets; the app's dialogs, Open and Save panels and floating panels that open after sharing starts and hang from no other window; and windows that hang from the shared window or from one of these, such as popovers and suggestion lists. A window that the app doesn't list belongs only if it is a sheet or hangs from one of them. A window of the system's panel services, such as an Open panel, belongs if it hangs from one of them or fills the window's sheet or the app's modal dialog. A new or restored document window never belongs, even if it hangs from the shared one. A menu can be used only if it hangs from the shared window or its family, so the app's icon in the menu bar and its menu can't. Many apps open the right-click menu as a window that hangs from nothing. For such a menu the host asks the app through Accessibility what is at the menu's centre and follows the answer up through its parents. The menu belongs to the window at the end only if the menu in the answer has exactly the menu window's place and size, the menu bar isn't on the way, and that window is one of the same app. The host asks again for each use, except for ten times as long as the last answer took, and takes no answer within a quarter of a second as a no. It forgets the answer when the menu leaves the screen. Such a menu isn't in the window's picture, so it is offered as a separate window, like a dialog. Its submenus are offered the same way, so a menu's own picture leaves them out. While any menu that doesn't belong to the family is open, a guest's keys are dropped. A window whose earlier windows aren't known, such as a dialog whose window has just closed, has no family. Being told about a dialog, opening it, its video, the mouse and typing all use this one rule.
- **Guest control.** Input is dropped unless the guest has control. **Allow Remote Control** gives it at once to guests of links made for control; any other guest has to ask, and the host's user answers. The target of each mouse event is checked just before it is posted, and keys are typed only while the window or its family has the keyboard. Typing can bring the app to the front, but never raises the shared window over another window of the app; for that the guest has to click in it. After a click that was refused, the guest's typing waits until one lands. System shortcuts are blocked. Paste keys work only if the text on the clipboard came from that guest; a **Paste** command in the right-click menu or another menu of the window is not blocked, so a guest with control can read what the host last copied. The number of messages is capped for each share link, so its guests share one allowance, and so are typed text, clipboard texts and resizes; releases of keys and buttons that a guest holds are never refused.
- **Limits.** One address gets 3 tries per pairing code and 3 new codes by request in 10 minutes; all addresses together get 30 of each. An address that has used its 3 tries gets a new code when it asks again. Ten wrong codes in a row pause pairing requests, and the code shown for one, for a minute, doubling up to a day. A code asked for on the host itself is not paused, and asking for one ends the pause. The lock-screen password can be tried every 5 seconds, with a 10-minute pause after 3 failures. The pauses survive a restart.

### What this does not cover

Port 7878 is plain HTTP and LiveKit signalling on port 7880 is a plain WebSocket. Media and data on ports 7881 and 7882 are encrypted by WebRTC, but the keys for that are agreed over signalling. The address proof does not protect against a machine that takes over the host's own IP address on an untrusted network: it could still get into the middle of the session, with everything in it, including a login password typed to unlock the host. Closing this needs authenticated signalling. Until then, Porthole is meant to run over Tailscale on any network that is not trusted. [SECURITY.md](../SECURITY.md) has the full list of limits.

## Files

Most files live in `~/Library/Application Support/Porthole` (config, pairings, share links, guess limits, markers, the LiveKit server's config and log; files with secrets are mode 0600) and `~/Library/Logs/Porthole`. Settings are in the defaults domain `io.github.muhammademanaftab.porthole`, and the viewer's secrets are in the Keychain. `porthole doctor` reads these files, and `porthole report` zips the logs and readouts with secrets removed; it does not include `config.json`.

## Version and licences

The version and build number are written once, in `Sources/PortholeCore/CLICommand.swift`. `bundle.sh`, `check-bundle.sh`, the Dock tiles and the `porthole` command all read them there, and the release workflow refuses a tag that does not match.

The app carries the licence texts of what is inside it in `Contents/Resources/licences`. [THIRD_PARTY.md](../THIRD_PARTY.md) says where they come from and which are still missing.

## Testing

- `scripts/test.sh` runs the Swift checks and the web tests.
- `scripts/check-bundle.sh` checks a built `dist/Porthole.app`.
- `scripts/check-deploy-restore.sh` simulates failures in the deploy script's rollback.
- Input and capture are tested on a real second Mac; tests on the Mac you work on never inject input.
