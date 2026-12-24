#!/usr/bin/env python3
"""Lets Pibot play songs with the Music app on this Mac.

  python3 pibot-mac.py --install      set it up, and start it whenever you log in
  python3 pibot-mac.py --uninstall    remove it

It only listens to your own Pibot, which has to know a secret made during setup.
It never adds, removes or likes anything in your library. Keep Music > Settings >
General > "Use Listening History" off on this Mac, so songs don't shape your
suggestions.

How a song is started: Apple's public song search finds its album, Music opens the
album at volume 0 and moves on to the song, and the sound goes to the AirPlay
speaker called Pibot. (The idea comes from longcw/music-mcp-server, MIT.)
"""
import argparse
import concurrent.futures
import getpass
import hmac
import http.client
import json
import os
import plistlib
import random
import re
import secrets
import shutil
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = os.path.expanduser("~/Library/Application Support/Pibot")
SETTINGS = os.path.join(HOME, "mac.json")
SCRIPT = os.path.join(HOME, "pibot-mac.py")
LABEL = "local.pibot.mac"
AGENT = os.path.expanduser("~/Library/LaunchAgents/%s.plist" % LABEL)
LOG = os.path.expanduser("~/Library/Logs/pibot-mac.log")
PORT = 8096
SPEAKER = "Pibot"
OTHER_VERSIONS = re.compile(r"karaoke|tribute|instrumental|\bcover\b|in the style of|made famous|ringtone|lullaby|8.?bit|\blive\b|\bremix\b|\bmix\)|workout", re.I)


class Problem(Exception):
    """Something to tell the person, in plain words."""


class Replaced(Exception):
    """A newer request came in."""


# ---------------------------------------------------------------- Music.app

def run(*command, timeout=40):
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Problem("Your Mac took too long to answer.")
    if "-1743" in done.stderr:
        raise Problem("Your Mac doesn't let me control Music yet. On the Mac, open System Settings, Privacy & Security, Automation, and turn on Music for Python.")
    if done.returncode:
        print("failed:", command[0], done.stderr.strip()[:300], flush=True)
        raise Problem("Music on your Mac didn't do what I asked.")
    return done.stdout.rstrip("\n")


def music(body, *args):
    return run("osascript", "-e", 'on run argv\ntell application "Music"\n%s\nend tell\nend run' % body, *map(str, args))


NOW = """set s to player state as text
if s is "stopped" then return s
try
set t to current track
return s & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & (player position as text) & linefeed & (duration of t as text)
on error
return s
end try"""


def number(text):
    try:
        return float(text.replace(",", "."))
    except ValueError:
        return 0.0


def playing(first=""):
    """What Music is doing, after 'first' if given."""
    got = music(first + "\n" + NOW).split("\n")
    if len(got) < 6:
        return {"state": got[0], "title": "", "artist": "", "album": "", "at": 0.0, "of": 0.0}
    return {"state": got[0], "title": got[1], "artist": got[2], "album": got[3], "at": number(got[4]), "of": number(got[5])}


def speakers():
    """(name, is this Mac, is chosen) for each speaker Music can use."""
    got = music("""set out to ""
repeat with p in (get properties of every AirPlay device)
set out to out & (name of p) & tab & (kind of p as text) & tab & (selected of p as text) & linefeed
end repeat
return out""")
    rows = [line.split("\t") for line in got.split("\n") if line.count("\t") == 2]
    return [(name, kind == "computer", chosen == "true") for name, kind, chosen in rows]


def use_speakers(names):
    if names:
        music("""set wanted to {}
repeat with n in argv
set end of wanted to AirPlay device (n as text)
end repeat
set current AirPlay devices to wanted""", *names)


# ---------------------------------------------------------------- finding songs

def plain(text):
    return re.sub(r"[\W_]+", " ", re.sub(r"[(\[].*?[)\]]", "", text.lower())).strip()


def apple(path, **asked):
    got = run("curl", "-sS", "--fail", "-m", "15", "https://itunes.apple.com/%s?%s" % (path, urllib.parse.urlencode(asked)), timeout=20)
    return json.loads(got)["results"]


def country():
    try:
        found = re.search(r"_([A-Z]{2})", run("defaults", "read", "-g", "AppleLocale"))
    except Problem:
        found = None
    return found.group(1).lower() if found else "us"


def depth(song):
    """Roughly how many skips it takes to reach a song on its album."""
    return song.get("trackNumber", 1) - 1 + sum((song.get("trackCount") or 12, 12)[i > 1] for i in range(1, song.get("discNumber", 1)))


def streamable(songs):
    return [s for s in songs if s.get("kind") == "song" and s.get("isStreamable") is not False and s.get("collectionId")]


def by(artist, songs):
    want = set(plain(artist).split())
    return [s for s in songs if want and want <= set(plain(s["artistName"]).split())]


def same_song(a, b):
    return plain(a["trackName"]) == plain(b["trackName"]) and plain(a["artistName"]) == plain(b["artistName"])


def find_song(words, artist, phrase, kind, store):
    """The best match, and a few others in case that's not the one."""
    ask = dict(media="music", entity="song", country=store, limit=40)
    songs = []
    if kind == "artist":
        songs = by(artist, streamable(apple("search", term=artist, attribute="artistTerm", **ask)))
        random.shuffle(songs)
    elif artist:
        songs = by(artist, streamable(apple("search", term=words + " " + artist, **ask)))
    if not songs:
        songs, words = streamable(apple("search", term=phrase, **ask)), phrase
    good = [s for s in songs if not OTHER_VERSIONS.search("%s %s" % (s["trackName"], s.get("collectionName", ""))) or OTHER_VERSIONS.search(phrase)] or songs
    if not good:
        return None, []
    exact = [s for s in good if plain(s["trackName"]) == plain(words)] if words else []
    best = exact[0] if exact and good.index(exact[0]) < 8 else good[0]
    # The same recording is often on several albums. One where it comes early starts much sooner.
    same = [s for s in good if same_song(s, best) and abs(s.get("trackTimeMillis", 0) - best.get("trackTimeMillis", 0)) < 4000]
    early = min(same, key=depth)
    others = []
    for s in good:
        if not any(same_song(s, o) for o in [best] + others):
            others.append(s)
    return (early if depth(best) > 3 and depth(early) <= depth(best) - 3 else best), others[:4]


def find_album(words, artist, phrase, store):
    ask = dict(media="music", entity="album", country=store, limit=15)
    albums = by(artist, apple("search", term=words + " " + artist, **ask)) if artist else []
    albums = [a for a in albums or apple("search", term=phrase, **ask) if a.get("collectionId")]
    good = [a for a in albums if not OTHER_VERSIONS.search(a["collectionName"]) or OTHER_VERSIONS.search(words)] or albums
    return good[0] if good else None


def album_songs(album_id, store):
    songs = [t for t in apple("lookup", id=album_id, entity="song", country=store) if t.get("kind") == "song"]
    return sorted(songs, key=lambda t: (t.get("discNumber", 1), t.get("trackNumber", 0)))


# ---------------------------------------------------------------- playing

class Player:
    def __init__(self):
        self.lock = threading.RLock()
        self.hands = threading.Lock()  # one thing at a time tells Music what to do
        self.job, self.before = 0, None
        self.now = {"step": "off"}
        self.looked, self.store = 0.0, ""
        self.awake = None  # keeps the Mac from dozing off in the middle of a song

    def show(self, job, **news):
        with self.lock:
            if job != self.job:
                raise Replaced
            self.now = dict(self.now, **news)

    def play(self, words, artist, phrase, kind):
        with self.lock:
            self.job += 1
            job = self.job
            self.now = {"step": "looking"}

        def go():
            with self.hands:
                try:
                    self.start(job, words, artist, phrase, kind)
                except Replaced:
                    pass
                except Exception as e:
                    if not isinstance(e, Problem):
                        print("play:", repr(e), flush=True)
                    with self.lock:
                        if job != self.job:
                            return
                    self.quiet()
                    with self.lock:
                        if job == self.job:
                            self.now = {"step": "failed", "error": str(e) if isinstance(e, Problem) else "Something went wrong on your Mac."}

        threading.Thread(target=go, daemon=True).start()

    def start(self, job, words, artist, phrase, kind):
        self.store = store = self.store or country()
        others = []
        if kind == "album":
            pick = find_album(words, artist, phrase, store)
            if not pick:
                raise Problem("I can't find that album on Apple Music.")
        else:
            pick, others = find_song(words, artist, phrase, kind, store)
            if not pick:
                raise Problem("I can't find that on Apple Music.")
        title, album = pick.get("trackName") or pick["collectionName"], plain(pick.get("collectionName", ""))
        self.show(job, step="opening", title=title, artist=pick["artistName"], album=pick.get("collectionName", ""),
                  others=[[o["trackName"], o["artistName"]] for o in others])
        listing = concurrent.futures.ThreadPoolExecutor(1).submit(album_songs, pick["collectionId"], store)  # while the album opens
        music("stop")
        choices = speakers()
        if self.before is None:
            self.before = {"volume": int(number(music("get sound volume"))), "shuffle": music("get shuffle enabled") == "true",
                           "speakers": [n for n, _, chosen in choices if chosen and not n.startswith(SPEAKER)]}
            self.awake = subprocess.Popen(["caffeinate", "-i"], stdin=subprocess.DEVNULL)
        here = [n for n, is_mac, _ in choices if is_mac]
        # Moving through an album is slow on an AirPlay speaker, so that part happens on the Mac, silently.
        music("set sound volume to 0\nset shuffle enabled to false")
        use_speakers(here)
        self.open_album(job, "music://music.apple.com/%s/album/%s" % (store, pick["collectionId"]), album, listing)
        try:
            songs = listing.result(20)
        except (Problem, concurrent.futures.TimeoutError):
            songs = []
        ids, names = [s["trackId"] for s in songs], [plain(s["trackName"]) for s in songs]
        skips = 0 if kind == "album" else ids.index(pick["trackId"]) if pick["trackId"] in ids else max(pick.get("trackNumber", 1) - 1, 0)
        self.move(job, skips, names)
        found = plain(playing()["title"])
        if found in names and skips < len(names) and names.index(found) != skips and names.count(names[skips]) == 1 and names.count(found) == 1:
            self.move(job, skips - names.index(found), names)  # Music had the album in a different order
        self.show(job)
        there = self.hand_over()
        now = self.rewind()
        self.turn_up()
        self.looked = time.time()
        self.show(job, step="playing", speaker="pibot" if there else "mac", title=now["title"] or title,
                  artist=now["artist"] or pick["artistName"], album=now["album"] or pick.get("collectionName", ""))

    def hand_over(self):
        """Send the sound to Pibot. It changes over while the song is running, because a change made while paused can stay silent."""
        there = []
        for _ in range(8):
            there = [n for n, _, _ in speakers() if n.startswith(SPEAKER)][:1]
            if there:
                break
            time.sleep(0.5)
        use_speakers(there or self.before["speakers"])
        return bool(there)

    def turn_up(self):
        music("set sound volume to (item 1 of argv as integer)", self.before["volume"] or 50)

    def rewind(self):
        """Back to the start of the song. Music refuses this while a song is still loading, and that's no reason to give up."""
        for n in range(10):
            now = playing("try\nset player position to 0\nend try")
            if now["title"] and now["at"] < 1.5:
                return now
            time.sleep(0.4)
        if now["title"] and now["at"] > 4:  # the button that goes to the start of the song, or to the one before if it's there already
            after = playing("try\nback track\nend try\ndelay 0.6")
            if after["title"] == now["title"]:
                return after
            now = playing("try\nnext track\nend try\ndelay 0.6")
        print("rewind: started %d seconds in" % now["at"], flush=True)
        return now

    def nudge(self):
        """Pibot hears nothing, so choose its speaker again."""
        music("set sound volume to 0")
        use_speakers([n for n, is_mac, _ in speakers() if is_mac])
        time.sleep(0.7)
        self.hand_over()
        self.rewind()
        self.turn_up()
        music("play")

    def open_album(self, job, link, album, listing):
        run("open", "-g", link)  # behind the other windows, so it doesn't get in the way
        began, again = time.time(), False
        while True:
            waited = time.time() - began
            if waited > 35:
                raise Problem("Music on your Mac opened the album but didn't start it. Is it signed in to Apple Music?")
            if waited > 9 and not again:  # the first try can get lost while Music is still starting, or because it's in the background
                again = True
                run("open", link)
            time.sleep(0.35)
            self.show(job)
            now = playing("try\nplay\nend try")  # until the album has loaded, this does nothing
            if now["state"] != "playing" or not now["title"]:
                continue
            if plain(now["album"]) == album:
                return
            if listing.done() and not listing.exception() and [plain(s["trackName"]) for s in listing.result()[:1]] == [plain(now["title"])]:
                return  # Music may name the album differently
            music("stop")  # it picked up something from before

    def move(self, job, count, names):
        done, verb = 0, "next track" if count > 0 else "previous track"
        while done < abs(count):
            some = min(4, abs(count) - done)
            self.show(job, step="moving", track=done, tracks=abs(count))
            music("""repeat (item 1 of argv as integer) times
set was to ""
try
set was to name of current track
end try
%s
repeat 60 times
delay 0.04
try
if name of current track is not was then exit repeat
end try
end repeat
end repeat""" % verb, some)
            done += some

    def quiet(self):
        """Stop, and leave Music the way it was."""
        before, self.before = self.before, None
        if self.awake:
            self.awake.terminate()
            self.awake.wait()
            self.awake = None
        try:
            music("stop")
            if before:
                use_speakers(before["speakers"])
                music("set sound volume to (item 1 of argv as integer)\nset shuffle enabled to (item 2 of argv is \"true\")", before["volume"], str(before["shuffle"]).lower())
        except Problem as e:
            print("putting Music back:", e, flush=True)

    def do(self, what):
        with self.lock:
            busy = self.now["step"] in ("looking", "opening", "moving")
            if what == "stop":
                self.job += 1
                was, self.now = self.now["step"], {"step": "off"}
            elif busy or self.now["step"] not in ("playing", "paused"):
                return
        with self.hands:
            if what == "stop":
                if was != "off":
                    self.quiet()
                return
            if what == "nudge":
                return self.nudge()
            verb = {"pause": "pause", "play": "play", "next": "next track", "previous": "previous track", "again": "try\nset player position to 0\nend try\nplay"}.get(what)
            if verb:
                music(verb)
        self.looked = 0.0

    def look(self):
        """What to tell Pibot. Asks Music at most once a second."""
        with self.lock:
            now, job = dict(self.now), self.job
        if now["step"] not in ("playing", "paused") or time.time() - self.looked < 1 or not self.hands.acquire(blocking=False):
            return now
        try:
            self.looked = time.time()
            real = playing()
            with self.lock:
                if job != self.job:
                    return dict(self.now)
                if real["state"] == "stopped":  # the album ended, or someone pressed stop on the Mac
                    self.now = {"step": "off"}
                    ended = True
                else:
                    ended = False
                    self.now.update(step="playing" if real["state"] == "playing" else "paused", at=round(real["at"]), of=round(real["of"]))
                    if real["title"]:
                        self.now.update(title=real["title"], artist=real["artist"], album=real["album"])
                now = dict(self.now)
            if ended:
                self.quiet()
        except Problem as e:
            print("looking:", e, flush=True)
        finally:
            self.hands.release()
        return now


# ---------------------------------------------------------------- answering the Pi

def make_handler(player, key):
    class Handler(BaseHTTPRequestHandler):
        timeout = 20

        def log_message(self, *a):
            pass

        def answer(self, data, code=200):
            body = json.dumps(data).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def known(self):
            if hmac.compare_digest(self.headers.get("X-Pibot-Key", "").encode(), key.encode()):
                return True
            self.answer({"error": "no"}, 403)
            return False

        def do_GET(self):
            if not self.known():
                return
            if self.path == "/now":
                return self.answer(player.look())
            if self.path != "/ready":
                return self.answer({"error": "?"}, 404)
            try:  # the first time, your Mac asks for permission, and this waits for the answer
                run("osascript", "-e", 'tell application "Music" to get player state', timeout=120)
                self.answer({"ok": True})
            except Problem as e:
                self.answer({"error": str(e)})

        def do_POST(self):
            if not self.known():
                return
            try:
                size = int(self.headers.get("Content-Length") or 0)
                data = json.loads(self.rfile.read(size)) if 0 < size < 4000 else {}
                if self.path == "/play":
                    words, artist, phrase = (str(data.get(k) or "")[:200].strip() for k in ("words", "artist", "phrase"))
                    if not phrase:
                        raise ValueError
                    player.play(words, artist, phrase, data.get("kind") if data.get("kind") in ("song", "album", "artist") else "song")
                elif self.path == "/do":
                    player.do(str(data.get("what")))
                else:
                    return self.answer({"error": "?"}, 404)
                self.answer(player.look())
            except (ValueError, TypeError, AttributeError):
                self.answer({"error": "bad request"}, 400)
            except Problem as e:
                self.answer({"step": "failed", "error": str(e)}, 200)

    return Handler


def serve():
    try:
        with open(SETTINGS) as f:
            key = json.load(f)["key"]
    except (OSError, ValueError, KeyError):
        sys.exit("Run this first: python3 pibot-mac.py --install")

    server = ThreadingHTTPServer(("0.0.0.0", PORT), make_handler(Player(), key))
    server.daemon_threads = True
    print("Ready for Pibot.", flush=True)
    server.serve_forever()


# ---------------------------------------------------------------- setting up

def tell_pi(pi, path, data, cookie=""):
    """(status, answer, cookie) from the Pi."""
    ask = urllib.request.Request(pi + path, json.dumps(data).encode(),
                                 dict({"Content-Type": "application/json", "X-Pibot": "1"}, **({"Cookie": cookie} if cookie else {})))
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(ask, timeout=20) as r:
            return r.status, json.load(r), (r.headers.get("Set-Cookie") or "").split(";")[0]
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.load(e), ""
        except ValueError:
            return e.code, {}, ""


def local_name():
    """This Mac's name on the home network, without .local."""
    try:
        return run("scutil", "--get", "LocalHostName")
    except Problem:
        return socket.gethostname().split(".")[0]


def agent(python):
    return plistlib.dumps({"Label": LABEL, "ProgramArguments": [python, "-u", SCRIPT], "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 10,
                           "ProcessType": "Interactive", "StandardOutPath": LOG, "StandardErrorPath": LOG})


def install(pi):
    if sys.platform != "darwin":
        sys.exit("This part goes on your Mac.")
    print("1. Checking that I can control Music. If your Mac asks, click OK or Allow.")
    try:
        music("get player state")
    except Problem as e:
        sys.exit("   " + str(e).replace("for Python", "for Terminal"))
    os.makedirs(HOME, mode=0o700, exist_ok=True)
    try:
        with open(SETTINGS) as f:
            key = json.load(f)["key"]
    except (OSError, ValueError, KeyError):
        key = secrets.token_hex(24)
    with open(os.open(SETTINGS, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        json.dump({"key": key}, f)
    if os.path.abspath(__file__) != SCRIPT:
        shutil.copyfile(os.path.abspath(__file__), SCRIPT)
    print("2. Starting the helper. Your Mac may ask whether Python can control Music, and whether it")
    print("   may accept incoming connections. Click OK or Allow each time.")
    os.makedirs(os.path.dirname(AGENT), exist_ok=True)
    with open(AGENT, "wb") as f:
        f.write(agent(os.path.realpath(sys.executable)))
    home = "gui/%d" % os.getuid()
    subprocess.run(["launchctl", "bootout", "%s/%s" % (home, LABEL)], capture_output=True)
    for _ in range(10):
        time.sleep(0.5)
        if subprocess.run(["launchctl", "bootstrap", home, AGENT], capture_output=True).returncode == 0:
            break
    for _ in range(20):
        time.sleep(0.5)
        try:
            c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=130)
            c.request("GET", "/ready", headers={"X-Pibot-Key": key})
            got = json.loads(c.getresponse().read())
            if got.get("error"):
                sys.exit("   %s\n   Then run this again." % got["error"])
            break
        except (OSError, ValueError, http.client.HTTPException):
            pass
    else:
        sys.exit("   The helper didn't start. Paste this to Claude: cat %s" % LOG.replace(os.path.expanduser("~"), "~"))
    print("3. Introducing this Mac to Pibot.")
    data, cookie = {"key": key, "port": PORT, "name": local_name()}, ""
    try:
        code, got, _ = tell_pi(pi, "/mac", data)
        if code == 401 and got.get("locked"):
            code, got, cookie = tell_pi(pi, "/unlock", {"pin": getpass.getpass("   Pibot's PIN: ")})
            if code != 200:
                sys.exit("   That PIN wasn't right. Run this again.")
            code, got, _ = tell_pi(pi, "/mac", data, cookie)
    except OSError as e:
        sys.exit("   I can't reach Pibot at %s (%s).\n   Check that the Pi is on. If your Mac just asked about finding devices on your network,\n   click Allow. Then run this again." % (pi, getattr(e, "reason", e)))
    if code == 404:
        sys.exit("   Your Pi still has the older Pibot. Update the Pi first, then run this again.")
    if code != 200:
        sys.exit("   Pibot said no (%s). Paste this to Claude." % code)
    if not got.get("reached"):
        sys.exit("   Pibot knows this Mac but can't reach it. Check System Settings > Network > Firewall: if it's on,\n   allow incoming connections for Python. Then run this again.")
    print("\nDone. Pibot can play songs with this Mac whenever it's awake and you're logged in.")
    if not got.get("speaker"):
        print("The sound comes from this Mac for now, because the Pi's speaker part isn't set up yet.")
    print("Try it: tell Pibot \"play comfortably numb\".")


def uninstall():
    subprocess.run(["launchctl", "bootout", "gui/%d/%s" % (os.getuid(), LABEL)], capture_output=True)
    for path in (AGENT, SETTINGS, SCRIPT, LOG):
        if os.path.exists(path):
            os.remove(path)
    print("Removed. Pibot can't use this Mac any more.")


def main():
    p = argparse.ArgumentParser(description="Lets Pibot play songs with the Music app on this Mac.")
    p.add_argument("--install", action="store_true", help="set it up, and start it when you log in")
    p.add_argument("--uninstall", action="store_true", help="remove it")
    p.add_argument("--pi", default="http://aibox.local:8095", help="Pibot's address")
    args = p.parse_args()
    if args.install:
        install(args.pi.rstrip("/"))
    elif args.uninstall:
        uninstall()
    else:
        serve()


if __name__ == "__main__":
    main()
