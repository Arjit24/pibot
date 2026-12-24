#!/usr/bin/env python3
"""Plays one Apple Music song by name in the Mac's Music app, and checks that
your library stays the same. It never adds, removes or likes anything.

  python3 play-song-test.py comfortably numb pink floyd
  python3 play-song-test.py --country in lag ja gale     (if your Apple Music is from India)

How: Apple's public song search finds the album, Music opens it, starts it at
volume 0 and skips to the song. (The idea comes from longcw/music-mcp-server, MIT.)
"""
import json
import re
import subprocess
import sys
import time
import urllib.parse

OTHER_VERSIONS = re.compile(r"karaoke|tribute|instrumental|cover|in the style of|made famous|ringtone|lullaby", re.I)


class Problem(Exception):
    pass


def run(*command, timeout=40):
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Problem("%s took too long to answer." % command[0])
    if "-1743" in done.stderr:
        raise Problem("Terminal isn't allowed to control Music yet. Turn it on in System Settings > "
                      "Privacy & Security > Automation > Terminal > Music, then try again.")
    if done.returncode:
        raise Problem((done.stderr or done.stdout).strip() or "%s failed." % command[0])
    return done.stdout.strip()


def music(line):
    return run("osascript", "-e", 'tell application "Music" to ' + line)


def apple(path, **asked):
    text = run("curl", "-sS", "--fail", "-m", "20", "https://itunes.apple.com/%s?%s" % (path, urllib.parse.urlencode(asked)))
    return json.loads(text)["results"]


def plain(text):
    return re.sub(r"[\W_]+", " ", re.sub(r"[(\[].*?[)\]]", "", text.lower())).strip()


def country():
    try:
        found = re.search(r"_([A-Z]{2})", run("defaults", "read", "-g", "AppleLocale"))
    except Problem:
        found = None
    return found.group(1).lower() if found else "us"


def search(words, store):
    songs = [s for s in apple("search", term=words, media="music", entity="song", country=store, limit=25) if s.get("kind") == "song"]
    # Keep Apple's order, but put karaoke, covers and the like last unless they were asked for.
    return sorted(songs, key=lambda s: bool(OTHER_VERSIONS.search("%s %s" % (s["trackName"], s.get("collectionName", ""))) and not OTHER_VERSIONS.search(words)))


def now():
    """(state, title, artist, album, position) of what Music is playing."""
    state = music("get player state as text")
    if state == "stopped":
        return state, "", "", "", 0.0
    try:
        title, artist, album, at = run(
            "osascript", "-e", 'tell application "Music"', "-e", "set t to current track", "-e",
            "return (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & (player position as text)",
            "-e", "end tell").split("\n")
        return state, title, artist, album, float(at.replace(",", "."))
    except (Problem, ValueError):
        return state, "", "", "", 0.0  # still loading


def library():
    return int(music("count tracks of library playlist 1")), int(music("count user playlists"))


def start(song, store):
    """Opens the album silently and moves to the song."""
    album = [t for t in apple("lookup", id=song["collectionId"], entity="song", country=store) if t.get("kind") == "song"]
    album.sort(key=lambda t: (t.get("discNumber", 1), t.get("trackNumber", 0)))
    ids = [t["trackId"] for t in album]
    skips = ids.index(song["trackId"]) if song["trackId"] in ids else max(song.get("trackNumber", 1) - 1, 0)
    link = "music://music.apple.com/%s/album/%s" % (store, song["collectionId"])
    first = plain(album[0]["trackName"]) if album else ""

    music("stop")
    run("open", link)
    began, reopened = time.time(), False
    while True:
        waited = time.time() - began
        if waited > 40:
            raise Problem("Music opened the album but didn't start it. Is Music signed in to Apple Music?")
        if waited > 12 and not reopened:
            reopened = True
            run("open", link)
        time.sleep(0.5)
        try:
            music("play")
        except Problem:
            continue  # the album hasn't loaded yet
        state, title, _, on, _ = now()
        if state != "playing" or not title:
            continue
        if plain(on) == plain(song["collectionName"]) or (first and plain(title) == first):
            break
        music("stop")  # it picked up something older
    for _ in range(skips):
        before = now()[1]
        music("next track")
        for _ in range(40):
            if now()[1] not in ("", before):
                break
            time.sleep(0.1)


def main():
    asked = sys.argv[1:]
    store = country()
    if "--country" in asked[:-1]:
        at = asked.index("--country")
        store = asked[at + 1].lower()
        del asked[at:at + 2]
    words = " ".join(asked).strip()
    if not words:
        raise Problem('Add a song name, like: python3 play-song-test.py "comfortably numb pink floyd"')
    songs = search(words, store)
    if not songs:
        raise Problem("Apple Music has no match for: " + words)
    song = songs[0]
    print("Found:    %s, by %s (%s)" % (song["trackName"], song["artistName"], song["collectionName"]))
    for other in songs[1:3]:
        print("  or:     %s, by %s (%s)" % (other["trackName"], other["artistName"], other["collectionName"]))

    print("Starting. macOS may ask if Terminal can control Music: click OK (or Allow).")
    before = library()
    volume, shuffle = music("get sound volume"), music("get shuffle enabled")
    began = time.time()
    try:
        music("set sound volume to 0")
        music("set shuffle enabled to false")
        start(song, store)
    finally:
        music("set shuffle enabled to " + shuffle)
        music("set sound volume to " + volume)
    took = time.time() - began

    _, title, artist, _, at = now()
    print("Playing:  %s, by %s (started in %d seconds)" % (title or "?", artist or "?", round(took)))
    print("Checking for 15 seconds...")
    time.sleep(15)
    state, _, _, _, later = now()
    after = library()

    right = plain(title) == plain(song["trackName"])
    moving = state == "playing" and later > at + 5
    clean = before == after
    print()
    print("Right song:         %s" % ("yes" if right else "NO"))
    print("Really playing:     %s" % ("yes" if moving else "NO"))
    print("Library unchanged:  %s (%d songs before, %d after; %d playlists before, %d after)" % ("yes" if clean else "NO", before[0], after[0], before[1], after[1]))
    return 0 if right and moving and clean else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Problem as why:
        print("\nIt didn't work: %s" % why)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit("\nStopped.")
