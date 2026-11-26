#!/usr/bin/env bash
# Throwaway Audiobookshelf server in Docker for development and the live tests.
#
#   scripts/dev-server.sh start   # http://localhost:13378, user root / cabs-dev-password
#   scripts/dev-server.sh stop    # removes the container and its data
#
# ACCESS_TOKEN_EXPIRY (seconds) shortens access tokens to exercise refresh.
set -euo pipefail

name=cabs-dev-abs
port="${ABS_PORT:-13378}"
image=ghcr.io/advplyr/audiobookshelf:2.38.0
username=root
password=cabs-dev-password
url="http://localhost:$port"

case "${1:-start}" in
stop)
  docker rm -f "$name" >/dev/null 2>&1 || true
  echo "Stopped $name"
  ;;
start)
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --rm --name "$name" -p "127.0.0.1:$port:80" \
    -e ACCESS_TOKEN_EXPIRY="${ACCESS_TOKEN_EXPIRY:-3600}" "$image" >/dev/null
  docker exec "$name" mkdir -p /audiobooks /podcasts

  for _ in $(seq 1 60); do
    curl -fsS "$url/healthcheck" >/dev/null 2>&1 && break
    sleep 1
  done
  curl -fsS "$url/healthcheck" >/dev/null

  curl -fsS -X POST "$url/init" -H 'Content-Type: application/json' \
    -d "{\"newRoot\":{\"username\":\"$username\",\"password\":\"$password\"}}" >/dev/null
  token=$(curl -fsS -X POST "$url/login" -H 'Content-Type: application/json' \
    -d "{\"username\":\"$username\",\"password\":\"$password\"}" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["user"]["accessToken"])')
  for library in 'Audiobooks:book:/audiobooks' 'Podcasts:podcast:/podcasts'; do
    IFS=: read -r library_name media_type folder <<<"$library"
    curl -fsS -X POST "$url/api/libraries" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
      -d "{\"name\":\"$library_name\",\"mediaType\":\"$media_type\",\"folders\":[{\"fullPath\":\"$folder\"}]}" >/dev/null
  done

  echo "Audiobookshelf running at $url (user $username, password $password)"
  echo "Live tests: ABS_TEST_URL=$url ABS_TEST_USERNAME=$username ABS_TEST_PASSWORD=$password scripts/test.sh --filter LiveServer"
  ;;
*)
  echo "usage: $0 [start|stop]" >&2
  exit 64
  ;;
esac
