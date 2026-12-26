import Foundation

public struct EnvFlag: Equatable, Sendable {
    public var name: String
    public var scope: String
    public var meaning: String
    public var defaultValue: String
    public var secret: Bool

    public init(_ name: String, _ scope: String, _ meaning: String, _ defaultValue: String, secret: Bool = false) {
        self.name = name; self.scope = scope; self.meaning = meaning; self.defaultValue = defaultValue; self.secret = secret
    }
}

public enum EnvFlags {
    public static let all: [EnvFlag] = [
        EnvFlag("PORTHOLE_HOME", "host, viewer", "folder for config.json, this Mac's ID, the Macs paired with it, share links, guess limits and state files; settings, the Keychain, logs and the watchdog stay shared, and the ports are the same unless that config.json changes them", "~/Library/Application Support/Porthole"),
        EnvFlag("PORTHOLE_LOG", "host, viewer", "debug: verbose (debug-level) lines for this process, like Settings > Verbose logging", "info"),
        EnvFlag("PORTHOLE_VERBOSE", "host, viewer", "1: the same as PORTHOLE_LOG=debug", "0"),
        EnvFlag("PORTHOLE_HOSTING", "app", "0 or 1: whether this run shares this Mac (the host role), without changing the saved Share this Mac switch", "the saved switch (off on a new install)"),
        EnvFlag("PORTHOLE_WATCHDOG", "host", "0 or 1: whether the watchdog watches this run, without changing the saved Keep running switch", "the saved switch"),
        EnvFlag("PORTHOLE_WATCHDOG_HANG_SECS", "watchdog", "seconds without a heartbeat before the watchdog samples and kills a hung host (at least 15)", "60"),
        EnvFlag("PORTHOLE_STAGE_IDLE_SECS", "host", "seconds the empty Stage waits before it is released (at least 5, at most 86400, which is a day)", "600"),
        EnvFlag("PORTHOLE_ENCODE_LOG", "host", "1: log every encoder sample (cost, fps, capture scale)", "0"),
        EnvFlag("PORTHOLE_ENCODE_BUDGET_MS", "host", "encode cost per frame above which the capture scale steps down", "30"),
        EnvFlag("PORTHOLE_TEXT_BATCH", "host", "how committed text (dictation, input methods, Paste as Keystrokes) is typed: 0 = one key pair per character; 1 or unset = key pairs carrying up to 200 UTF-16 units; a number = that many units (at most 2000)", "200"),
        EnvFlag("PORTHOLE_SHARE_ALLOW_CONTROL", "host", "Allow Remote Control for this run, not remembered (one switch for every share link): 1 = guests of control links may type and click at once; 0 = every link watches; other guests always ask", "the saved switch (off)"),
        EnvFlag("PORTHOLE_PAIR_HEADLESS", "host", "1: print pairing codes to standard output without opening the pairing window", "0"),
        EnvFlag("PORTHOLE_WEB_ROOT", "host", "folder served as the browser viewer instead of the bundled web files", "Contents/Resources/web"),
        EnvFlag("PORTHOLE_LIVEKIT_SERVER", "host", "path of the livekit-server binary to run", "the bundled one, then Homebrew's"),
        EnvFlag("PORTHOLE_SOUNDS", "viewer", "0: every sound cue is silent for this run; 1: cues play even with Settings › General › Sound Effects off", "the setting (on)"),
        EnvFlag("PORTHOLE_WHOLE_MAC", "host", "off, ask or always: whether viewers may open the whole Mac, for this run only", "the saved setting (ask)"),
        EnvFlag("PORTHOLE_CURTAIN", "host", "0 or 1: whether the privacy curtain covers this Mac while the whole Mac is shared, for this run only", "the saved switch (off)"),
        EnvFlag("PORTHOLE_SCREEN_MATCH", "host", "0 or 1: force the viewer-sized Stage as the whole Mac's screen (on by itself on a Mac with only a headless stub display)", "detected"),
        EnvFlag("PORTHOLE_AUTO_HIDE_BAR", "viewer", "0 or 1: whether shared windows hide their title bar until the pointer is near the top, for this run only", "the setting"),
        EnvFlag("PORTHOLE_COMPANIONS", "host", "0 or 1: whether dialogs and panels are offered as their own windows, for this run only", "the saved switch"),
        EnvFlag("PORTHOLE_FULLSCREEN_POLICY", "host", "stage: a full-screen window leaves full screen before it is shared; leave: it stays as it is", "stage"),
        EnvFlag("PORTHOLE_ROUTE", "viewer", "auto, local or tailscale: how the viewer reaches the host for this run (auto tries the same network first, then the saved or Tailscale address)", "the setting (auto)"),
        EnvFlag("PORTHOLE_OPEN", "viewer", "open the first window whose app and title contain this text (or id:<windowID>) once the list arrives", "unset"),
        EnvFlag("PORTHOLE_OPEN_UNLOCK", "viewer", "secs:password: porthole open asks a locked host to type this login password into its lock screen after secs seconds; the outcome is logged, the value never printed", "unset", secret: true),
        EnvFlag("PORTHOLE_COMMAND", "internal", "watchdog: run the watchdog loop (set by the launch agent); app: run the host", "app"),
        EnvFlag("PORTHOLE_WATCHDOG_RELAUNCH", "internal", "why the watchdog launched this host (login, crash, hang, remote, migrate, missingAfterQuit)", "unset"),
        EnvFlag("PORTHOLE_APP", "probe", "app whose window the probe opens", "TextEdit"),
        EnvFlag("PORTHOLE_AUDIO", "probe", "set: check that sound arrives", "unset"),
        EnvFlag("PORTHOLE_HOST", "probe", "host the probe connects to", "127.0.0.1"),
        EnvFlag("PORTHOLE_PW", "probe", "host password for the probe", "from config.json", secret: true),
        EnvFlag("PORTHOLE_DEVICE", "probe", "device ID the probe pairs as", "unset"),
        EnvFlag("PORTHOLE_SECRET", "probe", "pairing secret for PORTHOLE_DEVICE", "unset", secret: true),
        EnvFlag("PORTHOLE_PAIR_CODE", "probe", "6-digit code from porthole paircode on the host: the probe pairs with it first and connects as that device", "unset", secret: true),
        EnvFlag("PORTHOLE_EXPECT_UNPAIR", "probe", "set: expect the host to refuse this device", "unset"),
        EnvFlag("PORTHOLE_STREAM", "probe", "stream prefs to ask for, as key=value pairs separated by commas", "unset"),
        EnvFlag("PORTHOLE_CLIP_SEND", "probe", "text to send to the host clipboard", "unset"),
        EnvFlag("PORTHOLE_CLIP_EXPECT", "probe", "text expected back from the host clipboard", "unset"),
        EnvFlag("PORTHOLE_SCREEN", "probe", "set: open the first Whole Mac card instead of a window, and send no input", "unset"),
        EnvFlag("PORTHOLE_UNLOCK", "probe", "login passwords to try on a locked host, separated by |", "unset", secret: true),
        EnvFlag("PORTHOLE_UNLOCK_GAP", "probe", "seconds between unlock attempts", "6"),
        EnvFlag("PORTHOLE_P3", "probe", "set: run the resize, dialog and full-screen checks", "unset"),
        EnvFlag("PORTHOLE_P3_WATCH", "probe", "seconds the resize checks keep watching", "30"),
        EnvFlag("PORTHOLE_HOLD", "probe", "seconds to keep watching the picture", "unset"),
        EnvFlag("PORTHOLE_RECORD", "probe", "folder to save the received picture in, as numbered JPEG frames", "unset"),
        EnvFlag("PORTHOLE_STEPS", "probe", "with PORTHOLE_RECORD: a file of steps to play, one per line (wait, click, dbl, drag, scroll, type, key, size, resize)", "unset"),
    ]

    public struct Row: Equatable, Sendable {
        public var flag: EnvFlag
        public var current: String?
        public var known: Bool
    }

    public static func rows(environment: [String: String], setOnly: Bool) -> [Row] {
        var rows = all.map { Row(flag: $0, current: environment[$0.name], known: true) }
        let known = Set(all.map(\.name))
        for name in environment.keys.sorted() where name.hasPrefix("PORTHOLE_") && !known.contains(name) {
            rows.append(Row(flag: EnvFlag(name, "unknown", "not a flag Porthole reads", "-", secret: looksSecret(name)), current: environment[name], known: false))
        }
        return setOnly ? rows.filter { $0.current != nil } : rows
    }

    public static func looksSecret(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["PW", "PASS", "SECRET", "TOKEN", "KEY"].contains { upper.contains($0) }
    }

    public static func shown(_ row: Row) -> String {
        guard let v = row.current else { return "(unset)" }
        return row.flag.secret ? Scrubber.mask : v
    }

    public static func render(_ rows: [Row]) -> String {
        guard !rows.isEmpty else { return "No PORTHOLE_* flags are set in this environment." }
        let width = rows.map(\.flag.name.count).max() ?? 20
        return rows.map { r in
            "\(r.flag.name.padding(toLength: width, withPad: " ", startingAt: 0))  \(shown(r))\n" +
            "\(String(repeating: " ", count: width))  \(r.flag.meaning) [\(r.flag.scope); default \(r.flag.defaultValue)]"
        }.joined(separator: "\n")
    }

    public static func json(_ rows: [Row]) -> [[String: Any]] {
        rows.map { r in
            var o: [String: Any] = ["name": r.flag.name, "scope": r.flag.scope, "meaning": r.flag.meaning, "default": r.flag.defaultValue, "known": r.known]
            if r.current != nil { o["current"] = shown(r) }
            return o
        }
    }
}
