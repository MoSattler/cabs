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

# Podcasts: one folder per show, one file per episode.
podcast() { # podcast <show> <colour> <first episode number> <titles...>
  show=$1 colour=$2 number=$3
  shift 3
  d="/podcasts/$show"
  mkdir -p "$d"
  day=10
  first=1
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
    number=$((number + 1))
    day=$((day + 7))
  done
  cover "$colour" "$d/cover.jpg"
}
podcast "Field Notes Radio" 0xE07A5F 214 "The Salt Roads" "Lighthouse Keepers" "The Night Ferry"
podcast "Signal and Noise" 0x3D405B 87 "Why Bridges Hum" "The Sound of a Dead Mall"
