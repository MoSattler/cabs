#!/usr/bin/env python3
"""Audiobookshelf server in Docker with the sample library of the website's and README's screenshots.

  scripts/screenshot-server.py start    # http://localhost:13380, user root / cabs-screenshots-password
  scripts/screenshot-server.py arrive   # once the app has signed in: what the Inbox shows arrives
  scripts/screenshot-server.py stop     # removes the container and its data

Public-domain books and made-up podcasts at their real lengths, with covers from
scripts/screenshot-covers.swift. The audio is silence. Listening progress fills the Queue and
leaves Moby-Dick in chapter 28. The Inbox only takes in what reaches the server after the app's
first look, so three books and seven episodes wait for `arrive`. Episode dates count back from
today, so the newest reads "Today". ABS_PORT changes the port.
"""
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
import urllib.request
from datetime import datetime, timedelta, timezone
from email.utils import format_datetime
from xml.sax.saxutils import escape

NAME = "cabs-screenshots-abs"
IMAGE = "ghcr.io/advplyr/audiobookshelf:2.38.0"
URL = f"http://localhost:{os.environ.get('ABS_PORT', '13380')}"
USER, PASSWORD = "root", "cabs-screenshots-password"
# The feeds are served inside the container, at an address the server's SSRF filter is told to allow.
FEEDS = "http://localhost:8000"

MOBY = """Loomings|The Carpet-Bag|The Spouter-Inn|The Counterpane|Breakfast|The Street|The Chapel|The Pulpit|The Sermon|A Bosom Friend|Nightgown|Biographical|Wheelbarrow|Nantucket|Chowder|The Ship|The Ramadan|His Mark|The Prophet|All Astir|Going Aboard|Merry Christmas|The Lee Shore|The Advocate|Postscript|Knights and Squires|Knights and Squires|Ahab|Enter Ahab; to Him, Stubb|The Pipe|Queen Mab|Cetology|The Specksnyder|The Cabin-Table|The Mast-Head|The Quarter-Deck|Sunset|Dusk|First Night-Watch|Midnight, Forecastle|Moby Dick|The Whiteness of the Whale|Hark!|The Chart|The Affidavit|Surmises|The Mat-Maker|The First Lowering|The Hyena|Ahab's Boat and Crew""".split("|")

# (author, title, cover, length h:mm, chapters)
BOOKS = [
    ("Jane Austen", "Pride and Prejudice", "pride", "11:35", [f"Chapter {i}" for i in range(1, 62)]),
    ("Herman Melville", "Moby-Dick", "moby", "21:05", [f"{i}. {n}" for i, n in enumerate(MOBY, 1)] + [f"Chapter {i}" for i in range(len(MOBY) + 1, 136)] + ["Epilogue"]),
    ("Mary Shelley", "Frankenstein", "frankenstein", "8:33", [f"Letter {i}" for i in range(1, 5)] + [f"Chapter {i}" for i in range(1, 25)]),
    ("H. G. Wells", "The Time Machine", "timemachine", "3:22", [f"Chapter {i}" for i in range(1, 13)]),
    ("Arthur Conan Doyle", "A Study in Scarlet", "scarlet", "4:36", [f"Part One, Chapter {i}" for i in range(1, 8)] + [f"Part Two, Chapter {i}" for i in range(1, 8)]),
    ("Bram Stoker", "Dracula", "dracula", "15:30", [f"Chapter {i}" for i in range(1, 28)]),
    ("F. Scott Fitzgerald", "The Great Gatsby", "gatsby", "4:49", [f"Chapter {i}" for i in range(1, 10)]),
    ("George Eliot", "Middlemarch", "middlemarch", "31:40", ["Prelude"] + [f"Chapter {i}" for i in range(1, 87)] + ["Finale"]),
]

# (slug, title, author, description, cover, [(number, title, days ago, minutes, description)])
SHOWS = [
    ("field-notes-radio", "Field Notes Radio", "Field Notes Collective",
     "Stories from the edges of the map: remote places, odd borders and the people who keep them running. New episodes every Friday.",
     "fieldnotes", [
         (219, "The Night Ferry", 1, 48, "Every night at 23:40 a ferry leaves port with forty trucks, two cooks and one passenger who has made the crossing more than six hundred times. We ride along until sunrise."),
         (218, "Lighthouse Keepers", 8, 52, "The last staffed lighthouse on this coast closed in 1998. Its keeper never really left. A story about routine, weather logs and the sound of a foghorn at three in the morning."),
         (217, "The Salt Roads", 15, 44, "Long before motorways, salt moved across Europe on foot and by mule. We follow one of the old routes and meet the people who still walk it."),
         (216, "Islands That Aren't There", 22, 39, "For more than a century, a small island sat on nautical charts in the Coral Sea. Then a research ship sailed to it and found open water."),
         (215, "The Border Library", 29, 41, "A library where the reading room sits in one country and the stairs in another. Borrowing a book has never been so complicated."),
     ]),
    ("signal-and-noise", "Signal and Noise", "Signal and Noise",
     "The science of sound, from the hum of a bridge to the quietest room on Earth. Every other Saturday.",
     "signal", [
         (92, "Why Bridges Hum", 0, 36, "Stand under a long bridge on a windy day and you'll hear it sing. Engineers spend years making sure it doesn't sing too loudly. We find out why."),
         (91, "The Sound of a Dead Mall", 14, 41, "Empty shopping centres have a sound of their own, and a whole internet genre has grown around it. What makes reverb feel like nostalgia?"),
         (90, "How Quiet Is the Quietest Room?", 28, 33, "In an anechoic chamber you can hear your own heartbeat within minutes. Most people ask to leave within the hour. We stayed for two."),
         (89, "Whale Song in Shipping Lanes", 42, 45, "Container ships have made the oceans louder than they've been in millions of years. Whales are changing how they sing to be heard."),
     ]),
    ("the-long-commute", "The Long Commute", "The Long Commute",
     "One train, one city, every week: stories from the people who spend their mornings in transit.",
     "commute", [
         (63, "The 6:12", 2, 27, "The first train of the day carries bakers, nurses and one man who has never once missed it. We spend a week of mornings in carriage four."),
         (62, "Night Bus Philosophy", 9, 31, "Between midnight and five, the city's night buses become rolling living rooms. Drivers tell us what they've learned on the late shift."),
         (61, "The Conductor's Notebook", 16, 29, "For thirty years, a conductor wrote down one sentence about every shift. We read the notebook with her."),
         (60, "Standing Room Only", 23, 26, "Why are some trains always full and others always empty? A transport planner explains the hidden maths of the timetable."),
     ]),
    ("small-machines", "Small Machines", "Small Machines",
     "Short episodes about how everyday things work, twice a week.",
     "smallmachines", [
         (141, "The Zipper", 1, 18, "It took forty years, three inventors and a war to turn the zipper into something people trusted. Here's how the teeth actually lock."),
         (140, "Mechanical Watches", 4, 22, "No battery, no chip, and still accurate to a few seconds a day. Inside the escapement, the tiny mechanism that keeps the beat."),
         (139, "The Ballpoint Pen", 8, 17, "A ball, a tube and some very carefully chosen ink. Why it took decades to make a pen that didn't leak."),
         (138, "Elevators", 11, 24, "The safety brake that made skyscrapers possible, and why the close-door button may not do anything at all."),
     ]),
]

# What `arrive` adds, in this order, so the last one is on top of the Inbox.
ARRIVING_EPISODES = [("field-notes-radio", "The Salt Roads"), ("field-notes-radio", "Lighthouse Keepers"),
                     ("signal-and-noise", "The Sound of a Dead Mall"), ("the-long-commute", "The Conductor's Notebook"),
                     ("the-long-commute", "Night Bus Philosophy"), ("small-machines", "The Ballpoint Pen"),
                     ("small-machines", "Mechanical Watches")]
ARRIVING_BOOKS = ["The Time Machine", "The Great Gatsby", "Dracula"]

# Played a while ago: neither new nor in the Queue.
PLAYED = [("Field Notes Radio", "The Border Library"), ("Field Notes Radio", "Islands That Aren't There"),
          ("Signal and Noise", "Whale Song in Shipping Lanes"), ("Signal and Noise", "How Quiet Is the Quietest Room?"),
          ("The Long Commute", "Standing Room Only"), ("Small Machines", "Elevators")]
# In progress, so in the Queue, the last one on top; Moby-Dick follows, 42% into chapter 28.
STARTED = [("Frankenstein", 0.04, None), ("The Long Commute", 0, "The 6:12"), ("Small Machines", 0, "The Zipper"),
           ("Pride and Prejudice", 0.62, None), ("Field Notes Radio", 0.38, "The Night Ferry"), ("Signal and Noise", 0, "Why Bridges Hum")]

FEED_SERVER = """
const http = require('http'), fs = require('fs'), path = require('path')
const types = { '.xml': 'application/rss+xml', '.mp3': 'audio/mpeg', '.jpg': 'image/jpeg' }
http.createServer((request, response) => {
  const file = path.join('/feeds', decodeURIComponent(new URL(request.url, 'http://feeds').pathname))
  fs.stat(file, (error, stat) => {
    if (error || !stat.isFile()) return response.writeHead(404).end()
    response.writeHead(200, { 'Content-Type': types[path.extname(file)] ?? 'application/octet-stream', 'Content-Length': stat.size })
    fs.createReadStream(file).pipe(response)
  })
}).listen(8000)
"""


def docker(*args, stdin=None, check=True):
    return subprocess.run(["docker", *args], input=stdin, text=True, check=check, stdout=subprocess.PIPE,
                          stderr=None if check else subprocess.DEVNULL).stdout


def sh(script, stdin=None):
    return docker("exec", *(["-i"] if stdin is not None else []), NAME, "sh", "-c", script, stdin=stdin)


def silence(seconds, output, metadata):
    """An mp3 of silence, looped from /tmp/base.mp3, with ffmetadata (tags and chapters) from `metadata`."""
    sh(f"mkdir -p {shlex.quote(os.path.dirname(output))} && ffmpeg -loglevel error -y -stream_loop -1 -i /tmp/base.mp3"
       f" -f ffmetadata -i - -t {seconds} -map 0:a -map_metadata 1 -map_chapters 1 -c copy -id3v2_version 3 {shlex.quote(output)}",
       stdin=";FFMETADATA1\n" + "\n".join(metadata) + "\n")


def tag(key, value):
    return f"{key}=" + re.sub(r"([=;#\\\n])", r"\\\1", value)


def call(method, path, body=None, token=None):
    request = urllib.request.Request(URL + path, method=method, data=None if body is None else json.dumps(body).encode())
    request.add_header("Content-Type", "application/json")
    if token:
        request.add_header("Authorization", "Bearer " + token)
    with urllib.request.urlopen(request, timeout=120) as response:
        text = response.read().decode()
    try:
        return json.loads(text)
    except ValueError:
        return text


def signed_in():
    token = call("POST", "/login", {"username": USER, "password": PASSWORD})["user"]["accessToken"]
    return lambda method, path, body=None: call(method, path, body, token)


def healthy():
    try:
        return call("GET", "/healthcheck") is not None
    except OSError:
        return False


def wait(what, done):
    for _ in range(180):
        if done():
            return
        time.sleep(1)
    sys.exit(f"Timed out waiting for {what}")


def feed_url(slug):
    return f"{FEEDS}/{slug}/feed.xml"


def download(api, show_id, slug, titles):
    """Has the server download these episodes from the feed, one at a time and in order."""
    feed = api("POST", "/api/podcasts/feed", {"rssFeed": feed_url(slug)})["podcast"]
    for title in titles:
        api("POST", f"/api/podcasts/{show_id}/download-episodes", [e for e in feed["episodes"] if e["title"] == title])
        wait(title, lambda: any(e["title"] == title for e in api("GET", f"/api/items/{show_id}")["media"]["episodes"]))
        time.sleep(1.1)  # distinct times, so the order holds


def scan(api, library, count):
    api("POST", f"/api/libraries/{library['id']}/scan")
    wait(f"{count} books", lambda: api("GET", f"/api/libraries/{library['id']}/items?limit=0")["total"] >= count)


def make_media():
    with tempfile.TemporaryDirectory() as covers:
        subprocess.run(["swift", os.path.join(os.path.dirname(os.path.abspath(__file__)), "screenshot-covers.swift"), covers], check=True)
        docker("cp", covers + "/.", f"{NAME}:/covers")
    # An hour of silence, 16 kHz mono at 8 kbit/s; longer files loop it.
    sh("ffmpeg -loglevel error -y -f lavfi -t 3600 -i anullsrc=r=16000:cl=mono -ac 1 -b:a 8k /tmp/base.mp3")

    for author, title, cover, length, chapters in BOOKS:
        # Books that arrive later wait outside the library folder.
        folder = f"/{'arrivals' if title in ARRIVING_BOOKS else 'audiobooks'}/{author}/{title}"
        hours, minutes = map(int, length.split(":"))
        total = hours * 3600 + minutes * 60
        # Chapters of slightly uneven length, as read books have.
        weights = [1 + ((i * 37) % 11) / 20 for i in range(len(chapters))]
        scale = total / sum(weights)
        metadata = [tag("title", title), tag("artist", author), tag("album", title), "composer=LibriVox Volunteers", "genre=Classics"]
        start = 0.0
        for index, (name, weight) in enumerate(zip(chapters, weights)):
            end = total if index == len(chapters) - 1 else start + weight * scale
            metadata += ["[CHAPTER]", "TIMEBASE=1/1000", f"START={int(start * 1000)}", f"END={int(end * 1000)}", tag("title", name)]
            start = end
        silence(total, f"{folder}/{title}.mp3", metadata)
        sh(f"cp /covers/{cover}.jpg {shlex.quote(folder)}/cover.jpg")
        print("book", title)

    now = datetime.now(timezone.utc)
    for slug, title, author, description, cover, episodes in SHOWS:
        for number, name, _, minutes, _ in episodes:
            silence(minutes * 60, f"/feeds/{slug}/{number}.mp3", [tag("title", name), tag("artist", title), tag("album", title)])
        sizes = dict(line.split() for line in sh(f"cd /feeds/{slug} && stat -c '%n %s' *.mp3").splitlines())
        items = "\n".join(f"""    <item>
      <title>{escape(name)}</title>
      <guid isPermaLink="false">{slug}-{number}</guid>
      <pubDate>{format_datetime(now - timedelta(days=days, hours=1))}</pubDate>
      <description>{escape(text)}</description>
      <itunes:episode>{number}</itunes:episode>
      <itunes:duration>{minutes * 60}</itunes:duration>
      <enclosure url="{FEEDS}/{slug}/{number}.mp3" length="{sizes[f'{number}.mp3']}" type="audio/mpeg"/>
    </item>""" for number, name, days, minutes, text in episodes)
        sh(f"cp /covers/{cover}.jpg /feeds/{slug}/cover.jpg && cat > /feeds/{slug}/feed.xml", stdin=f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
  <channel>
    <title>{escape(title)}</title>
    <link>{FEEDS}/{slug}/</link>
    <description>{escape(description)}</description>
    <language>en</language>
    <itunes:author>{escape(author)}</itunes:author>
    <itunes:image href="{FEEDS}/{slug}/cover.jpg"/>
    <itunes:category text="Society &amp; Culture"/>
{items}
  </channel>
</rss>
""")
        print("feed", title)
    docker("exec", "-d", NAME, "node", "-e", FEED_SERVER)


def start():
    docker("rm", "-f", NAME, check=False)
    docker("run", "-d", "--rm", "--name", NAME, "-p", f"127.0.0.1:{URL.rsplit(':', 1)[1]}:80",
           "-e", "RATE_LIMIT_AUTH_MAX=0", "-e", "SSRF_REQUEST_FILTER_WHITELIST=localhost", IMAGE)
    sh("mkdir -p /audiobooks /podcasts")
    make_media()

    wait("the server", healthy)
    call("POST", "/init", {"newRoot": {"username": USER, "password": PASSWORD}})
    api = signed_in()
    books = api("POST", "/api/libraries", {"name": "Audiobooks", "mediaType": "book", "folders": [{"fullPath": "/audiobooks"}]})
    podcasts = api("POST", "/api/libraries", {"name": "Podcasts", "mediaType": "podcast", "folders": [{"fullPath": "/podcasts"}]})
    scan(api, books, len(BOOKS) - len(ARRIVING_BOOKS))

    for slug, *_ in SHOWS:
        feed = api("POST", "/api/podcasts/feed", {"rssFeed": feed_url(slug)})["podcast"]
        title = feed["metadata"]["title"]
        item = api("POST", "/api/podcasts", {
            "path": f"/podcasts/{title}",
            "folderId": podcasts["folders"][0]["id"],
            "libraryId": podcasts["id"],
            # The feed's artwork is "image"; creating a podcast downloads it from "imageUrl", as the web app sends it.
            "media": {"metadata": {**feed["metadata"], "imageUrl": feed["metadata"]["image"]}, "autoDownloadEpisodes": False},
        })
        # Oldest first, as a show's episodes came out.
        download(api, item["id"], slug, [e["title"] for e in reversed(feed["episodes"]) if (slug, e["title"]) not in ARRIVING_EPISODES])
        print("podcast", title)

    items = {}
    for library in (books, podcasts):
        for item in api("GET", f"/api/libraries/{library['id']}/items")["results"]:
            items[item["media"]["metadata"]["title"]] = api("GET", f"/api/items/{item['id']}?expanded=1")

    def progress(title, fraction, episode=None, finished=False):
        item = items[title]
        if episode is None:
            path, duration = item["id"], item["media"]["duration"]
        else:
            match = next(e for e in item["media"]["episodes"] if e["title"] == episode)
            path, duration = f"{item['id']}/{match['id']}", match["audioFile"]["duration"]
        current = duration if finished else max(1.0, duration * fraction)
        api("PATCH", f"/api/me/progress/{path}", {"currentTime": current, "duration": duration, "progress": current / duration, "isFinished": finished})
        time.sleep(1.1)  # distinct times, so the order holds

    for show, episode in PLAYED:
        progress(show, 1, episode, finished=True)
    for title, fraction, episode in STARTED:
        progress(title, fraction, episode)
    moby = items["Moby-Dick"]["media"]
    ahab = next(c for c in moby["chapters"] if c["title"] == "28. Ahab")
    progress("Moby-Dick", (ahab["start"] + (ahab["end"] - ahab["start"]) * 0.42) / moby["duration"])

    print(f"Audiobookshelf running at {URL} (user {USER}, password {PASSWORD})")
    print(f"Sign in on the simulator, then: {sys.argv[0]} arrive")


def arrive():
    api = signed_in()
    found = {library["mediaType"]: library for library in api("GET", "/api/libraries")["libraries"]}
    shows = {item["media"]["metadata"]["feedUrl"]: item["id"] for item in api("GET", f"/api/libraries/{found['podcast']['id']}/items")["results"]}
    for slug, title in ARRIVING_EPISODES:
        download(api, shows[feed_url(slug)], slug, [title])
    print("episodes arrived")
    for count, title in enumerate(ARRIVING_BOOKS, len(BOOKS) - len(ARRIVING_BOOKS) + 1):
        author = next(book[0] for book in BOOKS if book[1] == title)
        sh(f"mkdir -p {shlex.quote(f'/audiobooks/{author}')} && mv {shlex.quote(f'/arrivals/{author}/{title}')} {shlex.quote(f'/audiobooks/{author}/')}")
        scan(api, found["book"], count)
        time.sleep(1.1)
    print("books arrived")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "start"
    if command == "start":
        start()
    elif command == "arrive":
        arrive()
    elif command == "stop":
        docker("rm", "-f", NAME, check=False)
        print("Stopped", NAME)
    else:
        sys.exit(f"usage: {sys.argv[0]} [start|arrive|stop]")
