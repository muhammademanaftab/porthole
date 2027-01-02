# Porthole

[![ci](https://github.com/muhammademanaftab/porthole/actions/workflows/ci.yml/badge.svg)](https://github.com/muhammademanaftab/porthole/actions/workflows/ci.yml)

**Use another Mac's windows as if they were on the Mac in front of you.**

Porthole brings single windows from one Mac to another. Each one opens as a real window with its own Dock icon, sharp on a Retina screen, at up to 60 frames a second. Type, click, scroll and resize, and the real window on the other Mac follows. It is free and open source.

<p align="center">
  <a href="docs/video/porthole-demo.mp4"><img src="docs/images/demo-hero.png" width="820" alt="A Mac mini and a MacBook: a VS Code window that runs on the Mac mini is open on the MacBook through Porthole"></a>
  <br>
  <b><a href="docs/video/porthole-demo.mp4">▶ Watch the one-minute demo</a></b>
</p>

> **Early release (0.2.0).** 0.2.0 shows dialogs and right-click menus in the browser, and has security fixes, so update every Mac that runs Porthole. It is checked by automated tests. The newest screens in the app have had little use by hand, and downloads are not notarized by Apple yet, so the first open takes one extra step (below). Expect rough edges, and please report what you find.

## What you can do

| | |
|---|---|
| <img src="docs/images/demo-picker.png" alt="Porthole's window picker showing three windows on another Mac"> | <img src="docs/images/demo-typing.png" alt="Typing code into a VS Code window that runs on another Mac"> |
| **Pick a window.** Porthole lists the windows on your other Mac. Open one and it appears on this Mac. | **Work in it.** Keyboard shortcuts, dictation and input methods all reach the real app. |
| <img src="docs/images/demo-clipboard.png" alt="A line copied on one Mac and pasted into VS Code on the other"> | <img src="docs/images/demo-windows.png" alt="A code editor, a map and a playing video open side by side from another Mac"> |
| **Copy here, paste there.** The clipboard is shared both ways. | **Open as many as you like.** Code, maps, video with sound, each in its own window. |

- **One window at a time, or the whole screen.** Open as many windows as you like, each in its own portal, or open the whole screen.
- **Feels local.** Keyboard shortcuts, dictation, input methods, clipboard both ways, and sound from the shared app.
- **Works without a screen.** A headless Mac gets a virtual display sized to your screen when you open one of its windows.
- **Pair once.** A 6-digit code shown on the Mac you share pairs another Mac until you unpair it.
- **Unlock from afar.** If the shared Mac is locked, type its login password in the viewer.
- **Share a link.** Give someone a browser link to one window that expires by itself. Guests only watch unless you let them type and click.
- **Stays up.** A small watchdog restarts Porthole if it crashes or hangs.

<p align="center"><img src="docs/images/connect.png" width="480" alt="Porthole's Connect window listing Macs on the network, with paired and unpaired Macs"></p>

## How it works

```mermaid
flowchart LR
    subgraph shared["The Mac you share"]
        app["Porthole.app<br/>captures windows, types and clicks"]
        lk["livekit-server<br/>(bundled)"]
        app <--> lk
    end
    mac["Porthole.app on your Mac"] -- "pair, then video, sound and input" --> lk
    web["A browser"] -- "password or share link" --> lk
```

The same app runs on both Macs. On the Mac you share, turn on **Share this Mac**; it then captures each window with ScreenCaptureKit, sends it as HEVC or H.264 through a LiveKit server that runs inside the app, and replays your keyboard and mouse. Macs find each other with Bonjour on the same network and through Tailscale across networks. Port forwarding on a router is not supported. More detail is in [docs/design.md](docs/design.md).

## Requirements

- An Apple Silicon Mac with macOS 14 or later, on both ends.

To build from source you also need:

- Swift 6.1 or later (Xcode 16.3 or its Command Line Tools).
- `brew install livekit` (the server is copied into the app).
- Node 20 or later, only for the web tests.

## Install

### Download

1. Download `Porthole-<version>.zip` from the [latest release](https://github.com/muhammademanaftab/porthole/releases/latest) and unzip it.
2. Move `Porthole.app` to `/Applications`.
3. Porthole is not notarized by Apple yet, so macOS refuses to open it the first time. Clear the download flag once in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Porthole.app
   ```

   Or open it, then click **Open Anyway** in **System Settings › Privacy & Security**.
4. Do the same on the other Mac.

Each release lists a SHA-256 checksum, and `gh attestation verify Porthole-<version>.zip -R muhammademanaftab/porthole` checks that the zip was built by this repository's release workflow.

To put the `porthole` command on your PATH:

```sh
sudo mkdir -p /usr/local/bin
sudo ln -sf /Applications/Porthole.app/Contents/MacOS/porthole /usr/local/bin/porthole
```

### Build from source

```sh
scripts/bundle.sh && cp -R dist/Porthole.app /Applications/
scripts/install-cli.sh
```

If Porthole is already in `/Applications`, quit it and delete it before the `cp`. Copying over it leaves old files inside the app.

`install-cli.sh` links `porthole` into `~/bin` or `/usr/local/bin`; pass `--dir DIR` for another folder on your PATH.

The app is signed with a certificate named "Porthole Dev" if your keychain has one, and ad hoc otherwise. With ad hoc signing macOS asks for the permissions below again after every rebuild, so a self-signed code-signing certificate with that name saves time.

### First start

Porthole lives in the menu bar. A Mac that is not shared also shows its Dock icon. A shared Mac shows it only while one of Porthole's windows is open.

On the Mac you share, turn on **Settings › Sharing › Share this Mac**. It is off until you do. macOS then asks for these permissions:

| Permission | Which Mac | What it is for |
|---|---|---|
| **Screen Recording** | The one you share | Capturing its windows |
| **Accessibility** | The one you share | Typing, clicking and resizing |
| **Local Network** (macOS 15 and later) | Both | Finding and reaching each other on the same network |

You can change them later in **System Settings › Privacy & Security**. `porthole doctor` says what is missing.

While a Mac is shared, a small background agent called the watchdog opens Porthole at login and restarts it after a crash or a hang. Turn it off with **Settings › Sharing › Keep Porthole running on this Mac**. Choosing **Quit Porthole** keeps it closed until you open it or restart the Mac. When a shared Mac starts Porthole, it shows only the menu-bar icon.

### Update

1. Choose **Quit Porthole** in the menu.
2. Delete the old `Porthole.app` from `/Applications`, move the new one there, and clear the download flag as above.
3. Open it. Settings and pairings are kept.
4. Update your other Macs too. Some fixes are in the Mac you share, others in the Mac you view from.

Downloads are not signed with an Apple developer certificate, so macOS treats each version as a new app and asks for the permissions again. If Porthole is already in the Screen Recording or Accessibility list but does not work, remove it there with the minus button and add it again. macOS may also ask whether Porthole can use its own Keychain items.

Links to one window that were made with 0.1.0 stop working. Make new ones.

### Uninstall

1. Turn off **Settings › Sharing › Share this Mac**. This also removes the watchdog agent. Porthole opens again without sharing; choose **Quit Porthole**.
2. Clear its Screen Recording and Accessibility permissions with `tccutil reset All io.github.muhammademanaftab.porthole`, which works only while the app is still there. Then delete `/Applications/Porthole.app`, and the `porthole` link if you made one (`sudo rm /usr/local/bin/porthole`, or `scripts/install-cli.sh --uninstall`).
3. Delete its files and settings:

   ```sh
   rm -r ~/Library/Application\ Support/Porthole ~/Library/Logs/Porthole
   defaults delete io.github.muhammademanaftab.porthole
   ```

   The first folder also holds `Tiles`, the small apps that give shared windows their own Dock icons. If you kept one of them in the Dock, remove it there.

4. In Keychain Access, delete the items whose names start with "Porthole".
5. On your other Macs, unpair this one (**Paired Macs…** in the menu) and forget it (see below).

### Where files live

| Place | What is there |
|---|---|
| `~/Library/Application Support/Porthole` | The browser password and ports (`config.json`), this Mac's ID, the Macs paired with it, share links, limits on wrong guesses, recently opened windows, the LiveKit server's settings and log, and the small apps behind the Dock icons of shared windows (`Tiles`) |
| `~/Library/Preferences/io.github.muhammademanaftab.porthole.plist` | Settings and the list of Macs you view |
| `~/Library/Logs/Porthole` | Porthole's logs. Nothing is uploaded |
| Keychain | Pairing secrets and saved passwords for the Macs you view |
| `Porthole.app/Contents/Library/LaunchAgents` | The watchdog agent. Nothing is put in `~/Library/LaunchAgents` |

## Use

- **Pair:** pick the Mac in the Connect window and type the 6-digit code it shows. A code works for two minutes.
- **Open a window:** pick it from the list.
- **Whole screen:** pick "Main Display", or "This Mac's Screen" on a Mac without a screen. The shared Mac asks you first, unless you change **Allow Whole Mac** in its Sharing settings.
- **Locked Mac:** click **Unlock…** and type its password.
- **Browser:** open `http://<mac>:7878` and enter the password from the menu (**Copy Password**). When you copy something on the shared Mac, click **Copy here** in the page to get it on your computer. Browsers ask for that click on plain HTTP pages.
- **Share a link:** menu › **Share Window…**.
- **Unpair:** on the Mac you share, menu › **Paired Macs…**, or `porthole unpair <name>`. The other Mac loses access at once.
- **Forget a Mac you view:** right-click it in the Connect window and choose **Forget This Mac…**. This deletes the pairing and any saved password on the Mac you are using. To connect again you need a new code or the browser password.

### Share links and guests

A link opens in any browser on your network or tailnet, without the password. It lasts 24 hours unless you choose otherwise. A link to one window also ends when you log out or restart the shared Mac, or when that window closes. A link to the window picker shows all windows, so give it only to people who may see them all.

A guest of a one-window link hears nothing, because macOS gives Porthole the sound of the whole app and not of one window. If you want them to hear it, make the link with **Guests hear the whole app, also its other windows**, or with `porthole share --sound`. They then hear everything the app plays, also from its other windows and tabs, as long as no other window is shared. Guests of a link to the window picker always hear the shared apps.

Guests watch by default. There are two ways to let one type and click:

- **Allow one guest.** A guest can ask for control, and a notice on the shared Mac asks you. Your answer lasts until the guest leaves or reloads the page. A view-only link always asks.
- **Allow Remote Control** (in the menu, off by default). While it is on, guests of links made with **Guests may type and click** get control at once. Guests of view-only links still have to ask. Turning it off takes control away from every guest, also from one you allowed yourself.

A guest of a one-window link sees that window with its sheets, dialogs and menus, and not the app's other windows. With control they can type and click there, but system shortcuts are blocked, and typing does nothing while a menu that isn't the window's is open. Porthole refuses them if they ask to unlock the Mac, restart Porthole, open the whole screen or pair.

A guest can't use every window of the app: panels with a title bar but no close button, Settings or Find windows that are ordinary windows, and palettes or dialogs that were already open before you shared the window and aren't attached to it stay out of reach. A dialog that isn't attached to the window, such as the Open panel of some apps, shows over the window. So does the right-click menu of apps that don't attach it to the window, such as TextEdit: Porthole asks the app which window the menu belongs to. If the app doesn't say so clearly and quickly, the guest can't use that menu, and it has to be closed with a click somewhere else in the window. If you turn off **Show Dialogs as Their Own Windows** in the Windows settings of the shared Mac, such dialogs and menus still take the guest's clicks and keys but don't show.

A guest with control can do whatever that window can do. In a terminal, that means running commands as you. Porthole never sends a guest what you copy and blocks the usual paste keys unless the text came from the guest, but a guest can still paste the Mac's clipboard, and so read what you last copied, by choosing **Paste** in the right-click menu or another menu of the window. Give control only to people you trust with that window.

## Commands

```sh
porthole doctor          # check everything on this Mac
porthole machines        # Macs that share with Porthole
porthole ls <mac>        # a Mac's windows
porthole open <mac> <window>
porthole share [window]  # make a browser link
porthole log -f          # follow the logs
porthole env             # the PORTHOLE_* variables it reads
```

`porthole help` lists the rest.

## Security

- **Pairing.** The 6-digit code is used in a key exchange and never crosses the network. The pairing secret crosses it once, encrypted.
- **Paired Macs check each other.** The Mac you view from never sends the pairing secret, and it connects only to the Mac you paired with. An address has to prove that before Porthole connects to it. Only a saved Tailscale address skips this while Tailscale is on; there the encrypted answer proves it. An address that a router forwards cannot prove it, so it is not supported. Use Tailscale instead.
- **Passwords prove less.** A connection with the browser password, from a browser or from Porthole, cannot check which machine answers.
- **What is encrypted.** Video, sound, input and clipboard are encrypted by WebRTC. The web page and the connection set-up are not:

  | Port | Used for | Encrypted |
  |---|---|---|
  | 7878, TCP | Web page, pairing, asking to connect | No |
  | 7880, TCP | LiveKit connection set-up | No |
  | 7881, TCP | Video, sound, input and clipboard when UDP is blocked | Yes |
  | 7882, UDP | Video, sound, input and clipboard | Yes |

- **On a network you don't trust, use Tailscale.** It encrypts everything between your machines. Without it, someone who can read the traffic could see the browser password or take over a session. A machine that takes over your Mac's own address there could relay everything, including the login password you type to unlock the Mac. Pairing does not prevent that.
- **The browser password** gives full control of the shared windows. Keep it to yourself and use share links for other people.

[SECURITY.md](SECURITY.md) lists what is protected, the limits on wrong guesses and what is not covered.

Found a security problem? Please report it privately, as [SECURITY.md](SECURITY.md) explains, instead of opening a public issue.

## Develop

```sh
swift build
scripts/test.sh
scripts/deploy.sh   # install on another Mac over SSH; see --help
```

There are no code comments by convention; names and tests carry the meaning.

## About the demo video

The app windows in the video (VS Code, Maps and QuickTime Player) were recorded live from a second Mac through Porthole, including the typing, the resize and the paste. Porthole's own windows are redrawn from the app with sample names, so the video shows no real machine names. The film playing in it is *Big Buck Bunny*, © Blender Foundation, CC BY 3.0.

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md); issues marked [good first issue](https://github.com/muhammademanaftab/porthole/labels/good%20first%20issue) are a good place to begin, and the browser viewer needs only Node, not a Mac.

## Licence

MIT, see [LICENSE](LICENSE). Third-party software and media are listed in [THIRD_PARTY.md](THIRD_PARTY.md), and the licence texts are inside the app in `Contents/Resources/licences`, except some that THIRD_PARTY.md names as missing.
