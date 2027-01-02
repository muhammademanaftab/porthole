# Contributing to Porthole

Thanks for helping. This page covers how to find something to work on, what you need to build and test, and the house rules a pull request is reviewed against. Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Find something to work on

- Issues labelled [good first issue](https://github.com/muhammademanaftab/porthole/labels/good%20first%20issue) are small and say where to start.
- Issues labelled [help wanted](https://github.com/muhammademanaftab/porthole/labels/help%20wanted) are bigger, often a new feature.
- Comment on an issue before you start. The first person to comment is assigned, and an assigned issue is taken. This stops two people building the same thing.
- Keep to two open pull requests at a time, so reviews stay quick and others get a turn.
- For a new idea, open an issue first, so we can agree on the shape before you write code.
- Trying Porthole on your own Macs and reporting what broke is a real contribution too. The newest screens have had little use by hand.

## What you need

| To work on | You need |
|---|---|
| The browser viewer (`web/`) | Node 20 or later, on any operating system |
| The shared logic, the `porthole` command, the tests | An Apple Silicon Mac with macOS 14 or later and Swift 6.1 or later (Xcode 16.3 or its Command Line Tools) |
| The app itself | The same, plus `brew install livekit` |

The first build downloads the LiveKit and WebRTC libraries, about 700 MB, so it takes a while.

## Where the code lives

[docs/design.md](docs/design.md) explains every part. The short version:

- `Sources/PortholeCore` is logic with no user interface: messages, pairing, trust, routes, share links, input mapping. Put new logic here when you can, because everything here is unit tested.
- `Sources/PortholeSelfTest` holds the checks for `PortholeCore`. There is one file per area, and `main.swift` calls each one.
- `Sources/PortholeApp` is the app: the host (the Mac you share) and the viewer in one process.
- `Sources/PortholeCLI` is the `porthole` command.
- `web/` is the browser viewer. `porthole-core.js` holds its logic and `web/tests` checks it.
- The version and build number are in `Sources/PortholeCore/CLICommand.swift` and nowhere else.

## Run the tests

```sh
scripts/test.sh
```

This runs the Swift checks and the web tests. To run only the web tests:

```sh
node --test web/tests/*.test.js
```

If you changed how the app is built or packaged, also run:

```sh
scripts/bundle.sh && scripts/check-bundle.sh
```

`bundle.sh` copies the LiveKit server from Homebrew. That is fine for your own Macs, but its licence texts are missing, so `scripts/package.sh` refuses to make a download from it. To build a server that has them, use `scripts/build-livekit.sh` (it needs Go 1.27.5 or later) and pass the path it prints as `LIVEKIT_SERVER` to `bundle.sh`.

CI runs these for every pull request: the tests on macOS 15 and macOS 26, the web tests on Linux as well, and the bundle checks on macOS 26. A pull request that changes the scripts, the licences or the packages also runs the release build, without publishing anything.

A pull request that changes the app, the browser viewer or the packages also runs the real app on GitHub's Macs with macOS 26 and 27 (`ci-e2e`). It shares windows, opens them in a browser, and checks typing, menus, dialogs and links. It takes about 10 to 15 minutes, or longer when GitHub has no free Mac. If it was cancelled before it started, run it again. Don't run `ci-e2e/run.py` on your own Mac: it changes the default keychain and stops Porthole.

## Try your change

The tests cannot cover capture, typing or the windows themselves, so try those by hand and say in the pull request what you tried.

### With a Mac

- **With one Mac:** build the app with `scripts/bundle.sh`, open `dist/Porthole.app`, turn on **Settings › Sharing › Share this Mac**, then open `http://localhost:7878` in a browser on the same Mac. This exercises the host: capture, input, sound, clipboard and share links.
- **With two Macs:** install the app on both and pair them. Changes to pairing, discovery and the viewer's windows need this.
- `PORTHOLE_HOME=/some/folder` keeps `config.json`, this Mac's ID, the Macs paired with it, share links, guess limits and state files in another folder. It does not isolate a second Porthole:
  - Settings, the Keychain, logs and the watchdog are shared with your real one.
  - The ports are the same until you change them in that folder's `config.json`.
  - A copy that starts sharing stops another run of the same copy.
  - The watchdog looks only in the usual folder and would restart such a run after a minute. Turn off **Keep Porthole running on this Mac** first.
  - An app started from Terminal opens itself again without the variable. Quit Porthole, then use `open --env PORTHOLE_HOME=/some/folder dist/Porthole.app`.
- `porthole env` lists every `PORTHOLE_*` variable.
- `porthole doctor` checks permissions, ports and pairing on the Mac it runs on.

With ad hoc signing macOS asks for Screen Recording and Accessibility again after every rebuild. A self-signed code-signing certificate named "Porthole Dev" in your keychain avoids that (see the README).

### Without a Mac

The browser viewer can be tried on any computer. Both ways below need no `npm install`, and neither do the web tests.

- **The fake Mac:** `node web/dev/server.js` prints an address, a password and a few share links. It shows made-up windows with a moving picture, a dialog and a small menu-like window that opens with a right click, prints every input message it gets and answers **Ask to Control**. Stop it with Ctrl+C and start it again to see the page reconnect. It listens only on your own computer. Keep to five tabs: a browser holds no more than six connections to it at a time.
- **Pages without a connection:** `python3 -m http.server 8000 --directory web` serves the plain files, so every connection fails:

  | Address | What you see |
  |---|---|
  | `http://localhost:8000/` | The password form |
  | `http://localhost:8000/?share=x` | The error page of the window list |
  | `http://localhost:8000/?share=x&win=1` | "Can't Open This Window" |

The fake Mac has no real apps, no sound, no lock screen and no LiveKit connection, and it never sends what was copied. If your change touches one of these, say so in the pull request and a maintainer tries it on a Mac.

If the page uses a new helper from `porthole-core.js` (`PC.something`), add its name to the list in `web/tests/porthole-core.test.js`. That test fails until you do.

## Pull requests

- Branch from `main` and open the pull request against `main`.
- One change per pull request. A bug fix and a refactor are two pull requests.
- Write the title as a plain sentence that says what changed, like the ones in the log (`Rebuild an empty Stage when a viewer with a different screen size connects`). A short area prefix is fine (`README: ...`, `Probe: ...`).
- Link the issue in the description (`Closes #12`).
- Say which Macs and macOS versions you tried it on.

## House rules

Pull requests are reviewed against these, so checking them first saves a round trip:

- **No code comments.** Names and tests carry the meaning.
- **Tests come with the change.** Logic goes in `PortholeCore` with checks in `PortholeSelfTest`. Browser logic goes in `web/porthole-core.js` with tests in `web/tests`. For a bug, add a check that fails before the fix.
- **No new dependencies** without an issue that agrees to them first. Porthole depends on the LiveKit SDK and nothing else. Whatever goes into the app needs its licence text there too. [THIRD_PARTY.md](THIRD_PARTY.md) says where the texts come from. An update to a new major version of WebRTC needs new texts in `licences/webrtc.md`, and `check-bundle.sh` fails until its first line names that version.
- **Plain English** in the app, the command output and the docs. No hype words, and no em dashes: use commas, full stops, colons or brackets.
- **Never weaken a security check** to make something easier. Pairing, share links and the guess limits are described in [docs/design.md](docs/design.md), and [SECURITY.md](SECURITY.md) lists what users can rely on. A change there needs its reasoning in the pull request, and both pages must still be true afterwards.

## Privacy

Porthole shows people's screens, so nothing real belongs in the repository.

- Never commit real machine names, addresses, passwords, pairing codes or secrets. Tests use made-up names and neutral addresses.
- Check screenshots and logs for the same before you attach them to an issue or a pull request. `porthole report` removes secrets from what it collects, but read it before you share it.
- `scripts/deploy.local` holds your own machine's details and is ignored by git. Keep it that way.
- Security problems go through a private report, not an issue. See [SECURITY.md](SECURITY.md).

## AI-assisted pull requests

Welcome. Say in the description that an AI tool helped, and run the tests yourself before opening it. You are responsible for the change either way.

## Licence

By contributing you agree that your work is released under the [MIT License](LICENSE).
