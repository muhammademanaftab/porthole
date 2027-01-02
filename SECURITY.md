# Security

Porthole lets one Mac see and control windows on another, so a flaw here can be serious. This page says how to report one, which versions get fixes, and what Porthole does and does not protect against.

## Reporting a vulnerability

Report it privately through a GitHub security advisory on this repository: open the **Security** tab and choose **Report a vulnerability**, or go straight to [the form](https://github.com/muhammademanaftab/porthole/security/advisories/new). Only the maintainer can read it.

Please do not open a public issue, and do not disclose the problem publicly until a fix is available. Say what you found, how to reproduce it, and which version or commit you tested. Leave real machine names, passwords and pairing codes out of the report.

## Supported versions

Porthole is an early release. Fixes go into `main` and the next release; older releases are not patched.

## What Porthole protects

- **Pairing.** The 6-digit code is the key of a password-authenticated key exchange, so it never crosses the network, and each wrong try tests one code. A code works for two minutes. An address gets 3 tries per code, and a code ends after 30 wrong tries in total. The pairing secret crosses the network once, encrypted with the exchanged key. If a Mac answers with the Porthole ID of one you already paired with, Porthole asks before it replaces that pairing. The Mac you view from keeps it in the Keychain; the Mac you share keeps a hash of it in a file that only your user account can read.
- **Pairing requests.** Another Mac can ask the shared Mac to show a code. An address can get 3 new codes that way in 10 minutes, and all addresses together 30. Asking again while a code is shown gives the same code, or a new one once that address has used its 3 tries. Ten wrong codes in a row pause requests, and the code shown for one, for a minute. Each further ten double the pause, up to a day. This pause does not apply to a code you ask for on the shared Mac itself, and asking for one there ends the pause.
- **Connecting to a paired Mac.** Before a paired Mac connects, the address has to prove that it is the Mac it paired with, and the shared Mac only gives that proof for the address the request arrived on. Only a saved Tailscale address skips this step, while the Mac you view from is on Tailscale; there the encrypted answer alone shows that it is the right Mac. The pairing secret is not sent. The answer is encrypted with a key made from it and names the address to connect to, and the viewer refuses the answer if that is not the address it called. A saved browser password is never used for an address you paired with.
- **Who is accepted.** The shared Mac checks every message and every clipboard text it receives: the sender must be a Mac that is still paired, a viewer that connected with the browser password, or a guest whose link still works. What you copy goes only to Macs and password viewers that pass the same check and have a window open. Unpairing a Mac cuts it off at once.
- **Video, sound, input and clipboard** are encrypted by WebRTC. The limits below say when that is not enough.
- **Share links.** A link carries a random token, and the shared Mac stores only its hash. A guest of a one-window link gets that window and the sheets, dialogs, panels and menus that belong to it, and no other window. A one-window link carries no sound unless you choose it when you make the link. Links expire, and a link to one window also ends with the login session and works only while the window belongs to the same app.
- **Control for guests.** A guest watches until you allow control. **Allow Remote Control** is off by default. While it is on, only links made for control get it at once; a guest of a view-only link always has to ask you. Turning it off takes control away from every guest. A guest with control can click only in the shared window and what belongs to it, and type only while one of these has the keyboard and no other menu is open. A menu counts as the window's only if macOS or the app itself says so; without a clear answer it stays out of reach. System shortcuts are blocked, and the shared Mac limits how many messages, and how much text, it takes from the guests of each link. Every guest has their own control: allowing one never allows another. Porthole refuses guests who ask to unlock the Mac, restart Porthole, open the whole screen or pair.
- **Guessing the browser password.** Ten wrong passwords from one address pause that address for a minute, and each further ten double the pause, up to a day. Other addresses are not affected. The password is random, 12 characters long.
- **Guessing the login password** on the lock screen: at least 5 seconds between tries, and a pause of 10 minutes after 3 wrong ones.
- **Limits stay after a restart.** The pauses for wrong codes, browser passwords and login passwords are kept when Porthole restarts.
- **Clipboard.** Items that a password manager marks as private are not sent, in either direction between two Macs. Guests are never sent what you copy, and the usual paste keys do nothing for a guest unless the text on the clipboard came from that guest. A **Paste** command in a menu still works (see below).
- **Local files.** The files that hold the browser password, keys, pairings and links can be read only by your user account.

## Known limits

These are how Porthole works today, not vulnerabilities to report:

- **The web page and the connection set-up are not encrypted.** Port 7878 (web page, pairing, asking to connect) uses plain HTTP and port 7880 (LiveKit connection set-up) uses a plain WebSocket. Ports 7881 (TCP) and 7882 (UDP) carry video, sound, input and clipboard, encrypted by WebRTC. On a network you do not trust, someone who can read the traffic could see the browser password or a share link, or take over a session.
- **A machine that takes over the shared Mac's own address can relay everything.** On an untrusted network, a machine that answers for the shared Mac's own address could get between your Macs. It could then watch the windows, type, read the clipboard and see the login password you type to unlock the Mac. Pairing does not prevent this. Use Tailscale on such networks: it encrypts everything between your machines and checks which machine it is talking to.
- **Tailscale can stop during a session.** A Mac that is connected to a paired Mac over Tailscale notices this within about a second, leaves the connection and asks for proof before it connects again. A first attempt to reconnect may still leave over the ordinary network before that. A session that uses the browser password or a share link, in Porthole or in a browser, is not left. On a network you do not trust, quit Porthole on the Mac you view from and close its browser windows with Porthole before you turn Tailscale off.
- **Another VPN can count as Tailscale.** Porthole knows Tailscale by its addresses, such as 100.64.0.0 to 100.127.255.255. If another VPN on the Mac you view from uses one of these, Porthole takes it for Tailscale. When you turn Tailscale off, it then neither leaves the connection nor asks a saved Tailscale address for proof.
- **Forwarded addresses are not supported.** An address that a router forwards to a Mac cannot prove itself, so a paired Mac refuses it. Do not forward Porthole's ports to the internet. Use Tailscale.
- **Password connections cannot be proven.** Someone who connects with the browser password, in a browser or in Porthole, cannot tell whether the right machine answers. Pair your own Macs instead.
- **The browser password gives full control** of the shared windows. It can also open the whole screen, unless **Allow Whole Mac** is off (by default the shared Mac asks you first), and unlock the Mac for someone who knows its login password. Keep it to yourself and use share links for other people. To change it, quit Porthole, delete `config.json` in `~/Library/Application Support/Porthole` and open Porthole again. Pairings are kept, but ports you had changed in that file go back to 7878 and 7880.
- **A guest with control can do whatever the window can do.** In a terminal that means running commands as you, and in an Open dialog it means looking through your files. A guest can also paste the shared Mac's clipboard, and so read what you last copied, by choosing **Paste** in the right-click menu or another menu of the window. Porthole does not block that.
- **A one-window link with sound plays the whole app.** macOS gives Porthole the sound of an app, not of one window. A guest of a link made with sound also hears the app's other windows and tabs.
- **A link to the window picker shows every window** that Porthole can share. Anyone who has a link can use it until it expires or you revoke it (**Shared Links…** in the menu). If Porthole says that a link couldn't be revoked, it still works.
- **Most limits count per address.** Pairing also has the totals above, for all addresses together. When a total is reached, pairing requests from every Mac wait for a while. A code from **Pair a New Viewer…** on the shared Mac needs no request and still works.
- **One guest or device can slow down others.** Guests of the same link share its limits, and a device on your network can keep new connections from reaching the shared Mac. Sessions that are already open go on.
- **Macs on your network can see that you share.** The shared Mac announces its name, its Porthole ID and its addresses with Bonjour, and answers anyone who asks for its name on port 7878.
- **The shared Mac trusts paired Macs fully.** Unpair a Mac you no longer control (**Paired Macs…** in the menu, or `porthole unpair`).
- **Release builds are not notarized by Apple.** They are signed ad hoc, so macOS asks you to approve the app on first open. Each release lists a SHA-256 checksum for its download.

The design behind all of this is in [docs/design.md](docs/design.md).
