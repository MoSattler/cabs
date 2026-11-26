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
    -e ACCESS_TOKEN_EXPIRY="${ACCESS_TOKEN_EXPIRY:-3600}" -e RATE_LIMIT_AUTH_MAX=0 "$image" >/dev/null
  docker exec "$name" mkdir -p /audiobooks /podcasts

  for _ in $(seq 1 60); do
    curl -fsS "$url/healthcheck" >/dev/null 2>&1 && break
    sleep 1
  done
  curl -fsS "$url/healthcheck" >/dev/null

  curl -fsS -X POST "$url/init" -H 'Content-Type: application/json' \
    -d "{\"newRoot\":{\"username\":\"$username\",\"password\":\"$password\"}}" >/dev/null

  docker exec -i "$name" sh -s < "$(dirname "$0")/seed-media.sh"

  # api METHOD PATH [JSON]: signs in afresh each time, since access tokens may expire within seconds.
  api() {
    local token
    token=$(curl -fsS -X POST "$url/login" -H 'Content-Type: application/json' \
      -d "{\"username\":\"$username\",\"password\":\"$password\"}" |
      python3 -c 'import json,sys; print(json.load(sys.stdin)["user"]["accessToken"])')
    curl -fsS -X "$1" "$url$2" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' ${3:+-d "$3"}
  }
  json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

  for library in 'Audiobooks:book:/audiobooks:4' 'Podcasts:podcast:/podcasts:2'; do
    IFS=: read -r library_name media_type folder expected <<<"$library"
    id=$(api POST /api/libraries "{\"name\":\"$library_name\",\"mediaType\":\"$media_type\",\"folders\":[{\"fullPath\":\"$folder\"}]}" | json 'd["id"]')
    api POST "/api/libraries/$id/scan" >/dev/null
    for _ in $(seq 1 60); do
      [[ $(api GET "/api/libraries/$id/items?limit=0" | json 'd["total"]') -ge $expected ]] && break
      sleep 1
    done
  done

  # Some listening progress, so Continue listening and episode states have something to show.
  books=$(api GET /api/libraries | json '[l["id"] for l in d["libraries"] if l["mediaType"]=="book"][0]')
  pride=$(api GET "/api/libraries/$books/items" | json '[i["id"] for i in d["results"] if i["media"]["metadata"]["title"]=="Pride and Prejudice"][0]')
  api PATCH "/api/me/progress/$pride" '{"currentTime":60,"duration":135,"progress":0.44,"isFinished":false}' >/dev/null
  shows=$(api GET /api/libraries | json '[l["id"] for l in d["libraries"] if l["mediaType"]=="podcast"][0]')
  field_notes=$(api GET "/api/libraries/$shows/items" | json '[i["id"] for i in d["results"] if i["media"]["metadata"]["title"]=="Field Notes Radio"][0]')
  episodes=$(api GET "/api/items/$field_notes?expanded=1" | json '" ".join(e["id"] for e in sorted(d["media"]["episodes"], key=lambda e: e["publishedAt"]))')
  read -r oldest middle _ <<<"$episodes"
  api PATCH "/api/me/progress/$field_notes/$oldest" '{"currentTime":40,"duration":40,"progress":1,"isFinished":true}' >/dev/null
  api PATCH "/api/me/progress/$field_notes/$middle" '{"currentTime":12,"duration":40,"progress":0.3,"isFinished":false}' >/dev/null

  echo "Audiobookshelf running at $url (user $username, password $password)"
  echo "Live tests: ABS_TEST_URL=$url ABS_TEST_USERNAME=$username ABS_TEST_PASSWORD=$password scripts/test.sh --filter LiveServer"
  ;;
*)
  echo "usage: $0 [start|stop]" >&2
  exit 64
  ;;
esac
