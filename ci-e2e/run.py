import json, os, pathlib, re, signal, subprocess, threading, time, traceback, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
OUT = pathlib.Path(os.environ["OUT"])
OUT.mkdir(parents=True, exist_ok=True)
TEMP = pathlib.Path(os.environ["RUNNER_TEMP"])
NEW = HERE.parent / "dist/Porthole.app/Contents/MacOS"
LAB = TEMP / "lab.json"
DOCS = pathlib.Path.home() / "Documents"
results = []
BEGAN = time.time()
LIMIT = float(os.environ.get("LIMIT", "600"))


def late():
    return time.time() - BEGAN > LIMIT


def check(name, ok, note=""):
    word = "PASS" if ok else "FAIL"
    results.append((word, name, str(note)[:300]))
    print(f"{int(time.time() - BEGAN):4d} s  {word}  {name}  {str(note)[:900]}", flush=True)
    return ok


def run(args, wait=25, env=None, feed=None):
    try:
        p = subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=wait, env={**os.environ, **(env or {})}, input=feed)
        return p.returncode, (p.stdout + p.stderr).strip()
    except subprocess.TimeoutExpired as e:
        return None, f"no answer in {wait} s: {(e.stdout or b'')[-300:]!r}"


ANSWER = """
set seen to ""
tell application "System Events"
    repeat with agent in {"UserNotificationCenter", "SecurityAgent", "CoreServicesUIAgent"}
        if exists process agent then
            tell process agent
                repeat with w in windows
                    try
                        set seen to seen & agent & ": " & (value of static texts of w as text) & linefeed
                    end try
                    if (agent as text) is "SecurityAgent" then
                        try
                            set value of text field 1 of w to "test"
                        end try
                        try
                            click button "Always Allow" of w
                        end try
                    else
                        try
                            click button "Allow" of w
                        end try
                    end if
                end repeat
            end tell
        end if
    end repeat
end tell
return seen
"""


def answer_macos():
    code, text = run(["osascript", "-e", ANSWER], 15)
    if text:
        print("macOS asks:", text[:700], flush=True)
    return text


def asking(args, wait=40):
    p = subprocess.Popen([str(a) for a in args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    end, first = time.time() + wait, True
    while time.time() < end and p.poll() is None:
        time.sleep(3)
        if p.poll() is None:
            if first:
                screen(f"question-{int(time.time())}")
                first = False
            answer_macos()
    if p.poll() is None:
        p.kill()
        return None, "no answer; " + p.communicate()[0][-300:]
    return p.returncode, p.communicate()[0].strip()


def windows(name):
    text = run([TEMP / "windows"], 10)[1]
    (OUT / f"windows-{name}.txt").write_text(text)
    print(f"windows, {name}:\n{text}", flush=True)


def screen(name):
    print("load", os.getloadavg(), run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level", "hw.ncpu"])[1].split(), flush=True)
    try:
        subprocess.run(["screencapture", "-x", str(OUT / f"{name}.png")], timeout=10, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        print("no screenshot of", name, flush=True)


class Host:
    def __init__(self, folder, tag, **flags):
        self.log = open(OUT / f"host-{tag}.log", "a")
        env = {**os.environ, "PORTHOLE_HOSTING": "1", "PORTHOLE_WATCHDOG": "0", "PORTHOLE_WATCHDOG_RELAUNCH": "login", "PORTHOLE_PAIR_HEADLESS": "1", "PORTHOLE_LOG": "debug", **flags}
        self.folder = folder
        self.p = subprocess.Popen([str(folder / "porthole-host")], env=env, stdout=self.log, stderr=self.log)

    def up(self, seconds=40):
        end = time.time() + seconds
        while time.time() < end and self.p.poll() is None:
            code, text = run([self.folder / "porthole", "share", "--list"], 12)
            if code == 0:
                return True, text
            time.sleep(1)
        return False, f"exit {self.p.poll()}: {text}"

    def stop(self):
        self.p.send_signal(signal.SIGTERM)
        try:
            self.p.wait(15)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.wait()
        subprocess.run(["pkill", "-x", "porthole-host"])
        subprocess.run(["pkill", "-x", "livekit-server"])
        time.sleep(1)


class Guest:
    def __init__(self, browser, url):
        self.p = subprocess.Popen(["node", str(HERE / "guest.mjs"), browser, url, str(OUT)], cwd=HERE, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(OUT / f"{browser}.log", "a"), text=True, bufsize=1)
        self.dead = False
        self.first = self.read(60)

    def read(self, wait):
        box = []
        t = threading.Thread(target=lambda: box.append(self.p.stdout.readline()), daemon=True)
        t.start()
        t.join(wait)
        if box and box[0].strip():
            return json.loads(box[0])
        self.dead = True
        return {"error": "the browser did not answer"}

    def do(self, what, wait=70, **more):
        if self.dead or late():
            return {"error": "the browser stopped answering" if self.dead else "no time left"}
        try:
            self.p.stdin.write(json.dumps({"do": what, **more}) + "\n")
            self.p.stdin.flush()
        except OSError as e:
            return {"error": str(e)}
        return self.read(wait)

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(15)
        except Exception:
            self.p.kill()


def quiet(*args):
    subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def document(name, text="start\n"):
    path = DOCS / f"{name}.txt"
    path.write_text(text)
    quiet("open", "-a", "TextEdit", str(path))
    time.sleep(4)
    return path


def contains(path, text, seconds=8):
    end = time.time() + seconds
    while time.time() < end:
        if text.lower() in path.read_text().lower():
            return True
        time.sleep(0.5)
    return False


def links(value):
    if isinstance(value, dict):
        return [x for v in value.values() for x in links(v)]
    if isinstance(value, list):
        return [x for v in value for x in links(v)]
    return [value] if isinstance(value, str) and value.startswith("http") else []


def share(window, *options):
    code, text = run([NEW / "porthole", "share", window, *options, "--json"])
    print("share", code, re.sub(r"(#|=)[\w.~-]{16,}", r"\1…", text)[:500], flush=True)
    found = links(json.loads(text)) if code == 0 else []
    return found[0] if found else None


def has_keyboard(path, app="TextEdit", steady=6, seconds=60):
    end, since, seen, slowest = time.time() + seconds, None, {}, 0
    while time.time() < end:
        seen = desk("answers", app)
        slowest = max(slowest, seen.get("seconds", 9))
        good = seen.get("front") and seen.get("element") and path.stem in seen.get("title", "") and seen["seconds"] < 0.1
        since = (since or time.time()) if good else None
        if since and time.time() - since >= max(steady, 12 * slowest):
            print(f"{app} has the keyboard and answers quickly, slowest answer {slowest:.2f} s", flush=True)
            return True
        time.sleep(0.4)
    print(f"{app} never settled: {seen}, slowest answer {slowest:.2f} s", flush=True)
    return False


def typed(guest, path, text, name):
    guest.do("click", x=0.5, y=0.6)
    has_keyboard(path)
    guest.do("type", text=text)
    time.sleep(0.6)
    guest.do("key", key="Meta+s")
    return check(name, contains(path, text), repr(path.read_text()[-160:]))


def desk(*args, wait=20):
    code, text = run([TEMP / "desk", *args], wait)
    try:
        return json.loads(text)
    except ValueError:
        return {"error": text, "code": code} if text or code else {}


def menus_open(owner="TextEdit"):
    return [w for w in desk("windows") if w["layer"] == 101 and w["owner"] == owner and w["w"] >= 24]


def on_screen(win):
    return next((w for w in desk("windows") if w["id"] == win), None)


def in_place(seen, dialog, shared):
    parent, child = on_screen(shared), on_screen(dialog["win"])
    if not parent or not child:
        return False, "the window is gone"
    main, tab = seen["main"], (1200, 800)
    scale = main["w"] / parent["w"]
    size = min(scale, tab[0] / child["w"], tab[1] / child["h"])
    w, h = child["w"] * size, child["h"] * size
    x, y = main["x"] + (child["x"] - parent["x"]) * scale, main["y"] + (child["y"] - parent["y"]) * scale
    want = [min(max(x, 0), tab[0] - w), min(max(y, 0), tab[1] - h), w, h]
    have = [dialog[k] for k in "xywh"]
    near = child["x"] < parent["x"] + parent["w"] + 48 and child["x"] + child["w"] > parent["x"] - 48 and child["y"] < parent["y"] + parent["h"] + 48 and child["y"] + child["h"] > parent["y"] - 48
    off = [round(a - b, 1) for a, b in zip(have, want)]
    return all(abs(o) <= 3 for o in off) if near else None, f"off by {off}, {'over' if near else 'away from'} the window, parent {parent}, child {child}, main {main}"


def item(app, title):
    for m in desk("items", app):
        for i in m["items"]:
            if i["title"] == title:
                f = i["frame"]
                return m["id"], (f["x"] + f["w"] / 2 - m["x"]) / m["w"], (f["y"] + f["h"] / 2 - m["y"]) / m["h"]
    return None


def spot(app, title, win=None):
    for f in desk("find", app, title):
        w = on_screen(win or f["window"])
        if w and f["frame"]["w"] > 0 and (win is None or f["window"] == win):
            b = f["frame"]
            return w["id"], (b["x"] + b["w"] / 2 - w["x"]) / w["w"], (b["y"] + b["h"] / 2 - w["y"]) / w["h"]
    return None


def lab(key):
    try:
        return json.loads(LAB.read_text()).get(key, "")
    except (OSError, ValueError):
        return ""


def wait_for(what, seconds=6):
    end = time.time() + seconds
    while time.time() < end:
        if what():
            return True
        time.sleep(0.3)
    return False


def saved(guest, path, test, name):
    guest.do("key", key="Meta+s")
    return check(name, wait_for(lambda: test(path.read_text())), repr(path.read_text()[-120:]))


def fresh(guest, text):
    guest.do("click", x=0.5, y=0.6)
    time.sleep(0.5)
    guest.do("key", key="Meta+a")
    guest.do("type", text=text)
    time.sleep(0.4)
    guest.do("key", key="Meta+a")
    time.sleep(0.3)


def right_click(guest):
    guest.do("click", x=0.05, y=0.09, button="right")
    if not wait_for(menus_open, 5):
        print("RETRY  the right-click opened no menu", flush=True)
        guest.do("click", x=0.05, y=0.09, button="right")


def pick(guest, title, click=True):
    found = item("TextEdit", title)
    if not found:
        return {"error": f"no item {title}: {[[i['title'] for i in m['items']] for m in desk('items', 'TextEdit')]}"}
    return guest.do("mouse", win=found[0], x=found[1], y=found[2], click=click)


def closed(guest, name):
    gone = guest.do("dialogs", count=0, seconds=6)
    return check(name, gone.get("ok") and gone.get("mainFocused") and not menus_open(), {k: gone.get(k) for k in ("ok", "ms", "mainFocused")})


def text_menus(who, guest, path, shared):
    fresh(guest, "alpha beta")
    right_click(guest)
    seen = guest.do("dialogs", count=1, seconds=12)
    guest.do("shot", name=f"{who}-menu")
    screen(f"{who}-menu-mac")
    windows(f"{who}-menu")
    if not check(f"{who}: the right-click menu shows", seen.get("ok"), {k: seen.get(k) for k in ("ok", "ms", "dialogs")}):
        desk("escape")
        return
    ok, note = in_place(seen, seen["dialogs"][0], shared)
    check(f"{who}: the menu is in the right place", ok is not False, note)
    check(f"{who}: the menu fills its own picture", seen["dialogs"][0]["dark"] < 0.1, seen["dialogs"][0]["dark"])
    print(pick(guest, "Cut"), flush=True)
    saved(guest, path, lambda t: "alpha" not in t, f"{who}: a click on Cut in the menu's picture cuts")
    closed(guest, f"{who}: the menu goes away and the window has the focus again")
    guest.do("type", text="gamma delta")
    saved(guest, path, lambda t: "gamma delta" in t.lower(), f"{who}: typing goes to the window after the menu")

    guest.do("key", key="Meta+a")
    right_click(guest)
    guest.do("dialogs", count=1, seconds=12)
    print(pick(guest, "Transformations", click=False), flush=True)
    guest.do("dialogs", count=2, seconds=12)
    time.sleep(1.5)
    seen = guest.do("dialogs", count=2, seconds=5)
    guest.do("shot", name=f"{who}-submenu")
    screen(f"{who}-submenu-mac")
    windows(f"{who}-submenu")
    if check(f"{who}: the submenu shows too", seen.get("ok"), {k: seen.get(k) for k in ("ok", "ms", "dialogs")}):
        for d in seen["dialogs"]:
            ok, note = in_place(seen, d, shared)
            check(f"{who}: menu {d['win']} is in the right place", ok is not False, note)
            check(f"{who}: menu {d['win']} fills its own picture", d["dark"] < 0.1, d["dark"])
    print(pick(guest, "Make Upper Case"), flush=True)
    saved(guest, path, lambda t: "GAMMA DELTA" in t, f"{who}: a click in the submenu works")
    closed(guest, f"{who}: both menus go away")

    guest.do("key", key="Meta+a")
    right_click(guest)
    guest.do("dialogs", count=1, seconds=12)
    guest.do("key", key="Escape")
    closed(guest, f"{who}: Escape closes the menu")
    guest.do("key", key="Meta+a")
    right_click(guest)
    guest.do("dialogs", count=1, seconds=12)
    time.sleep(0.5)
    check(f"{who}: the menu is still open before an item is chosen", bool(menus_open()))
    guest.do("type", text="cu")
    guest.do("key", key="Enter")
    saved(guest, path, lambda t: "GAMMA" not in t.upper(), f"{who}: an item can be chosen with the keys")
    closed(guest, f"{who}: and the menu goes away")


def attack(guest, main, menu, at=(0.5, 0.5), over=None):
    def mouse(win, spot):
        return [{"t": "mouse", "win": win, "x": spot[0], "y": spot[1], "kind": k, "btn": 0, "clicks": 1, "mods": 0} for k in ("move", "down", "up")]

    keys = [{"t": "key", "win": w, "code": c, "down": d, "mods": 0} for w in (menu, main) for c in (125, 125, 36) for d in (True, False)]
    guest.do("send", messages=[{"t": "open", "win": menu}])
    time.sleep(0.8)
    guest.do("send", messages=[{"t": "text", "win": w, "s": "cut"} for w in (menu, main)] + keys)
    time.sleep(0.5)
    guest.do("send", messages=mouse(menu, at) + (mouse(main, over) if over else []))
    time.sleep(1.2)


def out_of_reach(name, guest, main, before, owner="TextEdit"):
    opened = menus_open(owner)
    windows(name.replace(" ", "-"))
    if not check(f"{name}: is open on the Mac", bool(opened)):
        return
    time.sleep(1.5)
    seen = guest.do("dialogs", count=1, seconds=2)
    screen(name.replace(" ", "-"))
    check(f"{name}: isn't offered to the guest", seen.get("dialogs") == [], seen)
    parent = on_screen(main)
    for m in opened:
        x, y = (m["x"] + m["w"] / 2 - parent["x"]) / parent["w"], (m["y"] + 30 - parent["y"]) / parent["h"]
        over = 0 < x < 1 and 0 < y < 1
        attack(guest, main, m["id"], (0.5, 0.2), (x, y) if over else None)
        check(f"{name}: menu {m['id']} is still open after the guest's keys and clicks", any(o["id"] == m["id"] for o in menus_open(owner)), f"{'over' if over else 'beside'} the shared window")
        guest.do("click", x=0.5, y=0.95)
        time.sleep(0.6)
    check(f"{name}: nothing changed", before == snapshot(), f"{before} -> {snapshot()}")
    desk("escape")
    time.sleep(0.4)
    if menus_open(owner):
        desk("escape")


def snapshot():
    return {"picked": lab("picked"), "texts": texts()}


def texts():
    return desk("texts", "TextEdit")


def dialogs_of(who, guest, shared):
    for title, key in (("Alert", "alert"), ("Open", "open")):
        at = spot("lab", title, shared)
        print(title, at, guest.do("click", x=at[1], y=at[2]), flush=True)
        if not wait_for(lambda: lab(key) == "open", 6):
            print(f"RETRY  the click on {title} opened nothing", flush=True)
            guest.do("click", x=at[1], y=at[2])
        seen = guest.do("dialogs", count=1, seconds=15)
        time.sleep(0.8)
        seen = guest.do("dialogs", count=1, seconds=5)
        guest.do("shot", name=f"{who}-{key}")
        screen(f"{who}-{key}-mac")
        windows(f"{who}-{key}")
        if not check(f"{who}: the {key} dialog shows", seen.get("ok") and lab(key) == "open", {k: seen.get(k) for k in ("ok", "ms", "dialogs")}):
            desk("escape")
            continue
        ok, note = in_place(seen, seen["dialogs"][0], shared)
        check(f"{who}: the {key} dialog is in the right place", ok is not False, note)
        dialog = seen["dialogs"][0]["win"]
        if key == "alert":
            field = spot("lab", "alert field", dialog)
            print(field, guest.do("mouse", win=dialog, x=field[1], y=field[2], click=True) if field else "no field", flush=True)
            guest.do("type", text="hello")
            button = spot("lab", "Take", dialog)
            print(button, guest.do("mouse", win=dialog, x=button[1], y=button[2], click=True) if button else "no button", flush=True)
            check(f"{who}: typing and a click reach the alert", wait_for(lambda: lab("alert") == "take hello"), lab("alert"))
        else:
            for tried in ("first try", "second try, after a pause"):
                guest.do("type", text="bbb")
                time.sleep(1)
                guest.do("key", key="Enter")
                if wait_for(lambda: lab("open") == "chose bbb.txt", 7):
                    break
                print(f"RETRY  {tried}: nothing chosen in the Open panel", flush=True)
            check(f"{who}: typing and Return reach the Open panel", lab("open") == "chose bbb.txt", f"{lab('open')}, {tried}")
        gone = guest.do("dialogs", count=0, seconds=8)
        check(f"{who}: the {key} dialog goes away and the window has the focus", gone.get("ok") and gone.get("mainFocused"), {k: gone.get(k) for k in ("ok", "ms", "dialogs", "mainFocused")})
        if lab(key) == "open":
            desk("escape")
    at = spot("lab", "text", shared)
    guest.do("click", x=at[1], y=at[2])
    guest.do("type", text=f"after {who} ")
    check(f"{who}: typing goes to the window afterwards", wait_for(lambda: f"after {who} " in lab("text")), lab("text"))


def password_url(win):
    config = json.loads((pathlib.Path.home() / "Library/Application Support/Porthole/config.json").read_text())
    return f"http://127.0.0.1:7878/?win={win}#pw={config['password']}"


def window_of(url):
    return int(re.search(r"win=(\d+)", url).group(1))


def part(work, *args):
    title = f"{work.__name__} {args[0] if args and isinstance(args[0], str) else ''}"
    if late():
        return check(f"{title} had time to run", False)
    print(f"\n---- {title}", flush=True)
    try:
        return work(*args)
    except Exception as e:
        screen(f"stopped-{work.__name__}")
        traceback.print_exc()
        check(f"{title} ran to the end", False, repr(e))


def viewer(who, url, browser="chrome"):
    guest = Guest(browser, url)
    for _ in range(3):
        seen = guest.do("open")
        if seen.get("ok"):
            break
        print("RETRY  no picture yet:", seen.get("overlay") or seen, flush=True)
    guest.do("shot", name=f"{who}-start")
    if not check(f"{who}: sees the window", seen.get("ok"), seen):
        print(guest.do("notes"), flush=True)
        if who == "guest":
            raise RuntimeError("no picture, so nothing after this would prove anything")
    return guest


def second_window(guest, main):
    other = document("other-notes", "private words here\n")
    a, b = on_screen(main), None
    for w in desk("windows"):
        if w["owner"] == "TextEdit" and w["title"].startswith("other-notes"):
            b = w
    print("shared", a, "other", b, flush=True)
    print(desk("move", "TextEdit", "other-notes", a["x"] + 60, a["y"] + 60, 420, 300), flush=True)
    before = snapshot()
    print(desk("rightclick", "TextEdit", "other-notes", 0.05, 0.25), flush=True)
    out_of_reach("another window's menu", guest, main, before)
    check("another window's file is unchanged", other.read_text() == "private words here\n", other.read_text())
    before = snapshot()
    print(desk("menubar", "TextEdit", "Edit"), flush=True)
    out_of_reach("a menu bar menu", guest, main, before)
    print(desk("close", "TextEdit", "other-notes"), flush=True)


def watching(shared):
    watch = viewer("view only", share("doc-main"))
    before = snapshot()
    print(desk("rightclick", "TextEdit", "doc-main", 0.05, 0.25), flush=True)
    seen = watch.do("dialogs", count=1, seconds=12)
    watch.do("shot", name="view-only-menu")
    check("view only: sees the menu", seen.get("ok"), seen.get("dialogs"))
    found = item("TextEdit", "Paste")
    if check("view only: the menu is open on the Mac", bool(found), menus_open()):
        attack(watch, shared, found[0], found[1:])
        watch.do("mouse", win=found[0], x=found[1], y=found[2], click=True)
        watch.do("key", key="Enter")
        time.sleep(1)
        check("view only: the menu stays open whatever they do", any(m["id"] == found[0] for m in menus_open()), watch.do("state").get("toast"))
    desk("escape")
    time.sleep(0.6)
    watch.do("click", x=0.5, y=0.6)
    watch.do("type", text="intruder99")
    watch.do("paste", text="intruder99")
    time.sleep(1.5)
    check("view only: nothing changed", before == snapshot(), f"{before} -> {snapshot()}")
    watch.close()


def lab_window():
    url = share("lab one", "--control")
    return url, window_of(url)


def lab_watching(shared):
    watch = viewer("view only, lab", share("lab one"))
    print(desk("press", "lab", "Alert", str(shared)), flush=True)
    seen = watch.do("dialogs", count=1, seconds=12)
    check("view only: sees the alert", seen.get("ok"), seen.get("dialogs"))
    if seen.get("dialogs"):
        dialog = seen["dialogs"][0]["win"]
        button = spot("lab", "Take", dialog)
        attack(watch, shared, dialog, button[1:])
        watch.do("mouse", win=dialog, x=button[1], y=button[2], click=True)
        time.sleep(1)
        check("view only: can't answer it", lab("alert") == "open", lab("alert"))
    if lab("alert") == "open":
        desk("escape")
    watch.close()


def sound_of_links(browser="chrome"):
    quiet_link = viewer("no sound", share("doc-main"), browser)
    heard = quiet_link.do("sound", seconds=6)
    check(f"{browser}: a one-window link has no sound, also when the page asks for it", "error" not in heard and not heard["playing"] and not heard["forced"], heard)
    quiet_link.close()
    loud = viewer("with sound", share("doc-main", "--sound"), browser)
    heard = loud.do("sound", seconds=15)
    check(f"{browser}: a link made with sound has it", heard.get("playing"), heard)
    loud.close()


def window_list(shared, browser="chrome"):
    own = viewer("window list", password_url(shared), browser)
    config = json.loads((pathlib.Path.home() / "Library/Application Support/Porthole/config.json").read_text())
    for tab in (False, True):
        seen = own.do("list", url=f"http://127.0.0.1:7878/#pw={config['password']}", win=shared, tab=tab)
        how = "in a new tab" if tab else "with a click"
        clean = config["password"] not in json.dumps(seen)
        check(f"{browser}: a window opens from the list {how}", bool(seen.get("width")), re.sub(re.escape(config["password"]), "…", json.dumps(seen)))
        check(f"{browser}: no password in the link or the address {how}", "href" in seen and clean)
        check(f"{browser}: the page has its content policy {how}", "default-src 'none'" in seen.get("policy", ""))
    refused = [n for n in own.do("notes").get("notes", []) if "Content Security Policy" in n or "Content-Security-Policy" in n]
    check(f"{browser}: the policy blocks nothing the page needs", not refused, refused)
    own.close()


def icon_menu(guest, main):
    before = snapshot()
    print(desk("icon", "lab"), flush=True)
    out_of_reach("a menu bar icon's menu", guest, main, before, "lab")


def end_of_session(host, guest, path):
    host.stop()
    stopped = time.time()
    told = wait_for(lambda: guest.do("state").get("overlay"), 30)
    check("the guest is told when Porthole on the Mac stops", told, f"{time.time() - stopped:.1f} s after the stop: {guest.do('state').get('overlay')}")
    joined = lambda: (OUT / "host-main.log").read_text(errors="replace").count("viewer joined")
    before = joined()
    fresh_host = Host(NEW, "main", PORTHOLE_SHARE_ALLOW_CONTROL="1")
    host.p, host.log = fresh_host.p, fresh_host.log
    check("Porthole starts again", *host.up())
    print("the page joined again:", wait_for(lambda: joined() > before, 60), flush=True)
    back = guest.do("picture", seconds=60, wait=90)
    check("the picture comes back by itself", back.get("ok"), back)
    if back.get("ok"):
        typed(guest, path, "back again 56", "the guest types again after the restart")
        right_click(guest)
        check("and gets the right-click menu", guest.do("dialogs", count=1, seconds=12).get("ok"))
        guest.do("key", key="Escape")
    code, text = run([NEW / "porthole", "share", "--revoke", "all"])
    time.sleep(4)
    ended = guest.do("state")
    check("revoking ends the guest's session", code == 0 and bool(ended.get("overlay")), f"{text} | {ended.get('overlay')}")
    check("a revoked link doesn't open", not guest.do("open", wait=90).get("ok"))


def everything():
    host = Host(NEW, "main", PORTHOLE_SHARE_ALLOW_CONTROL="1")
    ok, note = host.up()
    if not check("Porthole starts and shares", ok, note):
        screen("host-failed")
        return
    (OUT / "doctor.txt").write_text(run([NEW / "porthole", "doctor"], 60)[1])
    path = document("doc-main")
    url = share("doc-main", "--control")
    shared = window_of(url)
    guest = viewer("guest", url)
    typed(guest, path, "typed in chrome 4711", "guest: typing and Cmd+S reach the real window")
    guest.do("paste", text=" pasted 0815 ")
    time.sleep(1.5)
    saved(guest, path, lambda t: t.count("pasted 0815") == 1, "guest: their own text is pasted, once")
    part(text_menus, "guest", guest, path, shared)
    part(second_window, guest, shared)
    guest.close()
    part(watching, shared)
    part(sound_of_links)
    part(window_list, shared)

    own = viewer("password", password_url(shared))
    part(text_menus, "password", own, path, shared)
    own.close()

    lab_url, lab_id = lab_window()
    lab_guest = viewer("lab guest", lab_url)
    part(dialogs_of, "guest", lab_guest, lab_id)
    part(icon_menu, lab_guest, lab_id)
    lab_guest.close()
    part(lab_watching, lab_id)
    own = viewer("lab password", password_url(lab_id))
    part(dialogs_of, "password", own, lab_id)
    own.close()

    if os.environ.get("MORE"):
        fox_path = document("doc-firefox")
        fox = viewer("firefox", share("doc-firefox", "--control"), "firefox")
        typed(fox, fox_path, "typed in firefox 4711", "firefox: typing reaches the real window")
        part(text_menus, "firefox", fox, fox_path, window_of(share("doc-firefox")))
        fox.close()
        part(window_list, shared, "firefox")
        document("doc-safari")
        part(safari, share("doc-safari", "--control"))
        guest = viewer("guest again", url)
        part(end_of_session, host, guest, path)
        guest.close()


def safari(url):
    subprocess.run(["sudo", "safaridriver", "--enable"], timeout=30)
    driver = subprocess.Popen(["safaridriver", "-p", "4455"])
    time.sleep(2)

    def call(path, body):
        q = urllib.request.Request("http://127.0.0.1:4455" + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
        return json.load(urllib.request.urlopen(q, timeout=40))["value"]

    try:
        session = "/session/" + call("/session", {"capabilities": {"alwaysMatch": {"browserName": "safari"}}})["sessionId"]
        call(session + "/url", {"url": url})
        look = "const v=document.getElementById('video'),o=document.getElementById('overlay');return [v.videoWidth,v.videoHeight,v.currentTime,o.classList.contains('on')?o.textContent:'']"
        for _ in range(40):
            seen = call(session + "/execute/sync", {"script": look, "args": []})
            if seen[0] and not seen[3]:
                break
            time.sleep(1)
            answer_macos()
        screen("safari")
        check("the real Safari shows the window", bool(seen[0] and not seen[3]), seen)
    except Exception as e:
        screen("safari-failed")
        check("the real Safari shows the window", False, repr(e))
    finally:
        driver.kill()
        subprocess.run(["pkill", "-x", "Safari"])


for name in ("windows", "desk", "menus"):
    subprocess.run(["swiftc", "-o", str(TEMP / name), str(HERE / f"{name}.swift")], check=True)
app = TEMP / "lab.app/Contents"
(app / "MacOS").mkdir(parents=True, exist_ok=True)
subprocess.run(["swiftc", "-o", str(app / "MacOS/lab"), str(HERE / "lab.swift")], check=True)
(app / "Info.plist").write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.porthole.lab</string><key>CFBundleName</key><string>lab</string><key>CFBundleExecutable</key><string>lab</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>')
files = TEMP / "files"
files.mkdir(exist_ok=True)
for n in ("aaa", "bbb", "ccc"):
    (files / f"{n}.txt").write_text(n)
labs = subprocess.Popen([str(app / "MacOS/lab")], env={**os.environ, "LAB_OUT": str(LAB), "LAB_FILES": str(files)}, stdout=subprocess.DEVNULL, stderr=open(OUT / "lab.log", "w"))
keychain = str(TEMP / "test.keychain-db")
for args in (["create-keychain", "-p", "test", keychain], ["default-keychain", "-s", keychain], ["list-keychains", "-s", keychain], ["unlock-keychain", "-p", "test", keychain], ["set-keychain-settings", keychain]):
    subprocess.run(["security", *args])
document("first")


def measure(*apps, wait=75):
    for name in apps:
        print(f"\n---- measuring {name}", flush=True)
        measuring = subprocess.Popen([str(TEMP / "menus"), name])
        try:
            measuring.wait(wait)
        except subprocess.TimeoutExpired:
            measuring.kill()
            print("stopped", flush=True)


if os.environ.get("MEASURE"):
    measure("lab", "com.apple.TextEdit", wait=70)
try:
    everything()
except Exception as e:
    screen("stopped")
    traceback.print_exc()
    check("the test ran to the end", False, repr(e))
finally:
    subprocess.run(["pkill", "-x", "porthole-host"])
    labs.kill()
    if os.environ.get("MEASURE") and not late():
        page = TEMP / "a.html"
        page.write_text("<h1>one two</h1><select><option>one<option>two</select>")
        for args in (["-a", "Safari", str(page)], ["-a", "Google Chrome", str(page), "--args", "--no-first-run", "--no-default-browser-check"], ["-a", "Terminal"], [str(pathlib.Path.home())]):
            quiet("open", *args)
        time.sleep(10)
        measure("com.apple.finder", "com.apple.Safari", "com.google.Chrome", "com.apple.Terminal", wait=45)
    subprocess.run(["cp", "-R", str(pathlib.Path.home() / "Library/Logs/Porthole"), str(OUT / "logs")])

print("\nSUMMARY")
for word, name, note in results:
    print(word, name, "" if word == "PASS" else f"| {note}")
raise SystemExit(any(w == "FAIL" for w, _, _ in results))
