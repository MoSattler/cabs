#!/bin/sh
# Runs inside the dev-server container: generates short sample audiobooks and podcasts with ffmpeg.
# Silence stands in for narration, so tests and the simulator make no sound; titles are
# public-domain books and made-up shows.
set -eu

audio() { # audio <seconds> <output> [ffmpeg metadata args...]
  seconds=$1 output=$2
  shift 2
  ffmpeg -loglevel error -y -f lavfi -t "$seconds" -i "anullsrc=r=22050:cl=mono" -ac 1 -b:a 32k "$@" "$output"
}

cover() { # cover <hex colour> <output>
  ffmpeg -loglevel error -y -f lavfi -i "color=c=$1:s=600x600" -frames:v 1 "$2"
}

# Multi-file book: one mp3 per chapter.
d="/audiobooks/Jane Austen/Pride and Prejudice"
mkdir -p "$d"
for i in 1 2 3; do
  audio 45 "$d/0$i - Chapter $i.mp3" \
    -metadata title="Chapter $i" -metadata artist="Jane Austen" -metadata album="Pride and Prejudice" \
    -metadata composer="LibriVox Volunteers" -metadata track="$i"
done
cover 0xC9D6C1 "$d/cover.jpg"

# Single-file book with embedded chapters.
d="/audiobooks/Herman Melville/Moby-Dick"
mkdir -p "$d"
cat > /tmp/moby-chapters.txt <<'EOF'
;FFMETADATA1
title=Moby-Dick
artist=Herman Melville
album=Moby-Dick
composer=LibriVox Volunteers
[CHAPTER]
TIMEBASE=1/1000
START=0
END=40000
title=1. Loomings
[CHAPTER]
TIMEBASE=1/1000
START=40000
END=80000
title=2. The Carpet-Bag
[CHAPTER]
TIMEBASE=1/1000
START=80000
END=120000
title=3. The Spouter-Inn
EOF
ffmpeg -loglevel error -y -f lavfi -t 120 -i "anullsrc=r=22050:cl=mono" -i /tmp/moby-chapters.txt \
  -map 0:a -map_metadata 1 -map_chapters 1 -ac 1 -c:a aac -b:a 32k "$d/Moby-Dick.m4b"
cover 0x1F4E79 "$d/cover.jpg"

# Book without a cover, to exercise the placeholder.
d="/audiobooks/Mary Shelley/Frankenstein"
mkdir -p "$d"
audio 60 "$d/Frankenstein.mp3" -metadata title="Frankenstein" -metadata artist="Mary Shelley" -metadata album="Frankenstein"

# Book in a series (Author/Series/Sequence - Title).
d="/audiobooks/Arthur Conan Doyle/Sherlock Holmes/1 - A Study in Scarlet"
mkdir -p "$d"
audio 50 "$d/A Study in Scarlet.mp3" -metadata title="A Study in Scarlet" -metadata artist="Arthur Conan Doyle" -metadata album="A Study in Scarlet"
cover 0x2F4F4F "$d/cover.jpg"

# A format Cabs has the server convert while streaming (Opus in Ogg: iOS can't seek in it exactly).
d="/audiobooks/H. G. Wells/The Time Machine"
mkdir -p "$d"
ffmpeg -loglevel error -y -f lavfi -t 60 -i "anullsrc=r=48000:cl=mono" -c:a libopus -b:a 24k \
  -metadata title="The Time Machine" -metadata artist="H. G. Wells" -metadata album="The Time Machine" "$d/The Time Machine.opus"
cover 0x6B4E71 "$d/cover.jpg"

# chapters <mp3 with an ID3v2.3 tag> <start|end|title|picture or -|link or ->...
# Adds chapters that carry a picture and a link, as podcast files do. ffmpeg writes chapter
# titles only, so the frames are added to the file's tag here.
chapters() {
  node - "$@" <<'JS'
const fs = require('fs')
const [file, ...specs] = process.argv.slice(2)
const mp3 = fs.readFileSync(file)
if (mp3.toString('latin1', 0, 3) !== 'ID3' || mp3[3] !== 3) throw new Error(file + ' needs an ID3v2.3 tag')
const tagSize = (mp3[6] << 21) | (mp3[7] << 14) | (mp3[8] << 7) | mp3[9]
let end = 10 // of the tag's frames; padding may follow
while (end + 10 <= 10 + tagSize && mp3[end] !== 0) end += 10 + mp3.readUInt32BE(end + 4)
const frame = (id, body) => {
  const head = Buffer.alloc(10)
  head.write(id, 'latin1')
  head.writeUInt32BE(body.length, 4)
  return Buffer.concat([head, body])
}
const latin = (text) => Buffer.from(text, 'latin1')
const ids = specs.map((_, index) => latin('ch' + index + '\0'))
const chapterFrames = specs.map((spec, index) => {
  const [start, stop, title, picture, link] = spec.split('|')
  const times = Buffer.alloc(16, 0xff)
  times.writeUInt32BE(start * 1000, 0)
  times.writeUInt32BE(stop * 1000, 4)
  const parts = [ids[index], times, frame('TIT2', latin('\0' + title))]
  if (picture !== '-') parts.push(frame('APIC', Buffer.concat([latin('\0image/jpeg\0\x03\0'), fs.readFileSync(picture)])))
  if (link !== '-') parts.push(frame('WXXX', latin('\0\0' + link)))
  return frame('CHAP', Buffer.concat(parts))
})
const contents = frame('CTOC', Buffer.concat([latin('toc\0'), Buffer.from([3, specs.length]), ...ids]))
const body = Buffer.concat([mp3.subarray(10, end), contents, ...chapterFrames])
const head = Buffer.from(mp3.subarray(0, 10))
;[21, 14, 7, 0].forEach((shift, index) => (head[6 + index] = (body.length >> shift) & 127))
fs.writeFileSync(file, Buffer.concat([head, body, mp3.subarray(10 + tagSize)]))
JS
}

# Podcasts: one folder per show, one file per episode.
podcast() { # podcast <show> <colour> <first episode number> <titles...>
  show=$1 colour=$2 number=$3
  shift 3
  d="/podcasts/$show"
  mkdir -p "$d"
  day=10
  first=1
  for last in "$@"; do :; done
  for title in "$@"; do
    audio 40 "$d/Episode $number.mp3" \
      -metadata title="Ep. $number: $title" -metadata artist="$show" -metadata album="$show" \
      -metadata date="2026-11-$day" -metadata track="$number"
    # A show's first episode carries a picture of its own in its file, as some feeds' do.
    if [ "$first" = 1 ]; then
      cover 0xF2CC8F /tmp/episode.jpg
      ffmpeg -loglevel error -y -i "$d/Episode $number.mp3" -i /tmp/episode.jpg -map 0:a -map 1:v -c copy \
        -id3v2_version 3 -disposition:v attached_pic /tmp/episode.mp3
      mv /tmp/episode.mp3 "$d/Episode $number.mp3"
      first=0
    fi
    # Its last episode has chapters with pictures and links.
    if [ "$#" -gt 1 ] && [ "$title" = "$last" ]; then
      ffmpeg -loglevel error -y -i "$d/Episode $number.mp3" -map 0:a -c copy -id3v2_version 3 /tmp/episode.mp3
      mv /tmp/episode.mp3 "$d/Episode $number.mp3"
      cover 0x81B29A /tmp/chapter-1.jpg
      cover 0x3D5A80 /tmp/chapter-2.jpg
      chapters "$d/Episode $number.mp3" \
        "0|15|Cold open|/tmp/chapter-1.jpg|https://example.com/$number/cold-open" \
        "15|30|The story|/tmp/chapter-2.jpg|-" \
        "30|40|Credits|-|https://example.com/$number/credits"
    fi
    number=$((number + 1))
    day=$((day + 7))
  done
  cover "$colour" "$d/cover.jpg"
}
podcast "Field Notes Radio" 0xE07A5F 214 "The Salt Roads" "Lighthouse Keepers" "The Night Ferry"
podcast "Signal and Noise" 0x3D405B 87 "Why Bridges Hum" "The Sound of a Dead Mall"
