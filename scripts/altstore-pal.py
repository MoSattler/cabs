#!/usr/bin/env python3
# Publishes a version of Cabs on AltStore PAL (https://faq.altstore.io/developers/distribute-with-altstore-pal).
# .github/workflows/altstore-pal.yml runs it once Apple has approved the version for the App Store, which notarizes it
# too, with the ID of the alternative distribution package (ADP) Apple then makes for it:
#   python3 scripts/altstore-pal.py <ADP ID>
# It waits until AltStore has processed the ADP, attaches the ADP's files, unchanged, to the version's GitHub release,
# and adds the version to docs/altstore-pal.json, the source AltStore PAL reads from the website. A release can't hold
# the ADP's folders, so the source maps each file to its download with assetURLs (Make a Source › App Versions).
# Standard library, git and gh only.
import json
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile
from datetime import datetime, timezone

SOURCE = pathlib.Path("docs/altstore-pal.json")
LISTING = pathlib.Path("fastlane/metadata/en-US")
PROJECT = "Cabs.xcodeproj/project.pbxproj"
ALTSTORE = "https://api.altstore.io"
ADP_ID = re.compile(r"[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}")


class Failure(Exception):
    pass


def altstore(method, path, body=None):
    """AltStore's REST API (https://faq.altstore.io/developers/rest-api): the HTTP status and the JSON reply."""
    request = urllib.request.Request(
        ALTSTORE + path, method=method, data=None if body is None else json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "User-Agent": "cabs-release"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            status, text = response.status, response.read()
    except urllib.error.HTTPError as error:
        status, text = error.code, error.read()
    try:
        return status, json.loads(text or b"{}")
    except json.JSONDecodeError:
        return status, {"reply": text.decode(errors="replace")[:300]}


def download_url(adp_id):
    """Waits until AltStore has processed the ADP. Apple tells AltStore about each new ADP (the marketplace's
    notifications in App Store Connect); if AltStore hasn't heard of this one, it's asked to process it (Process ADP)."""
    deadline = time.monotonic() + 20 * 60
    asked = False
    while True:
        status, reply = altstore("GET", f"/adps/{adp_id}")
        if status == 200 and reply.get("downloadURL"):
            return reply["downloadURL"]
        if status == 404 and not asked:
            status, reply = altstore("POST", "/adps", {"adpID": adp_id})
            if not 200 <= status < 300:
                raise Failure(f"AltStore didn't take ADP {adp_id} for processing: HTTP {status} {reply}")
            asked = True
        elif status not in (200, 404):
            raise Failure(f"AltStore answered HTTP {status} for ADP {adp_id}: {reply}")
        if time.monotonic() > deadline:
            raise Failure(f"AltStore hasn't processed ADP {adp_id} within 20 minutes ({reply}). Run the workflow again later.")
        print(f"Waiting for AltStore to process ADP {adp_id} ({reply.get('status', 'not found yet')})…", flush=True)
        time.sleep(30)


def unpack(archive, folder):
    """The ADP's files by name: manifest.json, signature and one encrypted .ipa per variant. Their bytes are kept as
    they are, as AltStore asks."""
    files = {}
    folder.mkdir()
    with zipfile.ZipFile(archive) as adp:
        for entry in adp.infolist():
            if entry.is_dir():
                continue
            path = pathlib.PurePosixPath(entry.filename)
            if path.is_absolute() or ".." in path.parts:
                raise Failure(f"The ADP has a file outside its folder: {entry.filename}")
            if path.name in files:
                raise Failure(f"The ADP has two files named {path.name}, which can't both be assets of one release.")
            if path.name not in ("manifest.json", "signature") and path.suffix != ".ipa":
                raise Failure(f"The ADP has a file this script doesn't know: {entry.filename}")
            files[path.name] = folder / path.name
            with adp.open(entry) as source, open(files[path.name], "wb") as target:
                shutil.copyfileobj(source, target)
    for name in ("manifest.json", "signature"):
        if name not in files:
            raise Failure(f"The ADP has no {name}.")
    return files


def git_show(tag, path):
    return subprocess.run(["git", "show", f"{tag}:{path}"], capture_output=True, check=True).stdout


def permissions(tag):
    """Everything the app can ask for, from the project as tagged (Make a Source › App Permissions). AltStore won't
    install an app with an entitlement or a usage description its source doesn't list."""
    project = git_show(tag, PROJECT).decode()
    privacy = {key: json.loads(text) if text.startswith('"') else text
               for key, text in re.findall(r'\bINFOPLIST_KEY_(\w+UsageDescription) = ("(?:[^"\\]|\\.)*"|[^;]*);', project)}
    for path in set(re.findall(r'\bINFOPLIST_FILE = "?([^";]+)"?;', project)):
        privacy |= {key: text for key, text in plistlib.loads(git_show(tag, path)).items() if key.endswith("UsageDescription")}
    # The App Store's signing adds beta-reports-active, and AltStore doesn't want the two IDs listed.
    entitlements = {"beta-reports-active"}
    for path in set(re.findall(r'\bCODE_SIGN_ENTITLEMENTS = "?([^";]+)"?;', project)):
        entitlements |= plistlib.loads(git_show(tag, path)).keys()
    entitlements -= {"application-identifier", "com.apple.developer.team-identifier"}
    return {"entitlements": sorted(entitlements), "privacy": dict(sorted(privacy.items()))}


def attach(tag, files):
    """Uploads the files to the version's release and returns each one's download URL."""
    subprocess.run(["gh", "release", "upload", tag, *map(str, files.values()), "--clobber"], check=True)
    assets = json.loads(subprocess.run(["gh", "release", "view", tag, "--json", "assets"], capture_output=True,
                                       check=True).stdout)["assets"]
    uploaded = {asset["name"]: asset for asset in assets}
    for name, path in files.items():
        if name not in uploaded or uploaded[name]["size"] != path.stat().st_size:
            raise Failure(f"The release {tag} doesn't have {name} as uploaded.")
    return {name: uploaded[name]["url"] for name in files}


def publish(adp_id):
    with tempfile.TemporaryDirectory() as temp:
        temp = pathlib.Path(temp)
        url = download_url(adp_id)
        if not url.startswith("https://"):
            raise Failure(f"AltStore's download isn't https: {url}")
        request = urllib.request.Request(url, headers={"User-Agent": "cabs-release"})
        with urllib.request.urlopen(request, timeout=600) as response, open(temp / "adp.zip", "wb") as archive:
            shutil.copyfileobj(response, archive)
        files = unpack(temp / "adp.zip", temp / "adp")

        manifest = json.loads(files["manifest.json"].read_bytes())
        try:
            bundle_id, version, build = manifest["bundleId"], manifest["shortVersionString"], manifest["bundleVersion"]
            apple_id, minimum_ios = str(manifest["appleItemId"]), manifest["minimumSystemVersions"]["ios"]
            variants = {pathlib.PurePosixPath(variant["assetPath"]).name for variant in manifest["variants"]}
        except (KeyError, TypeError) as error:
            raise Failure(f"The ADP's manifest.json has no {error}.") from None
        if not variants or variants != {name for name in files if name.endswith(".ipa")}:
            raise Failure(f"The ADP's variants aren't the ones its manifest.json lists: {sorted(variants)}.")

        source = json.loads(SOURCE.read_text())
        app = next((app for app in source["apps"] if app["bundleIdentifier"] == bundle_id), None)
        if app is None:
            raise Failure(f"{SOURCE} has no app {bundle_id}.")
        if app.setdefault("marketplaceID", apple_id) != apple_id:
            raise Failure(f"The ADP is the app {apple_id}, but {SOURCE} lists {app['marketplaceID']}.")
        tag = f"v{version}"
        if subprocess.run(["gh", "release", "view", tag], capture_output=True).returncode != 0:
            raise Failure(f"There's no GitHub release {tag} for the ADP's version.")
        # The listing is the App Store's, so the two say the same.
        for key, file in (("name", "name.txt"), ("subtitle", "subtitle.txt"), ("localizedDescription", "description.txt")):
            app[key] = (LISTING / file).read_text().strip()
        app["appPermissions"] = permissions(tag)
        # Any variant's size will do.
        size = max(path.stat().st_size for name, path in files.items() if name.endswith(".ipa"))

        urls = attach(tag, files)

    entry = {
        "version": version,
        "buildVersion": build,
        "marketingVersion": version,
        "date": datetime.now(timezone.utc).date().isoformat(),
        "downloadURL": urls["manifest.json"],
        "assetURLs": {pathlib.PurePosixPath(name).stem: url for name, url in urls.items()},
        "size": size,
        "minOSVersion": minimum_ios,
    }
    # AltStore offers the first version as the latest one, so newest first.
    versions = [entry] + [listed for listed in app["versions"] if listed["version"] != version]
    app["versions"] = sorted(versions, key=lambda listed: [int(part) for part in listed["version"].split(".")], reverse=True)
    SOURCE.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
    print(f"{SOURCE} lists {version} ({build}), with the ADP attached to the release {tag}.")


if __name__ == "__main__":
    try:
        if len(sys.argv) != 2 or not ADP_ID.fullmatch(sys.argv[1]):
            raise Failure("Usage: python3 scripts/altstore-pal.py <ADP ID>, the UUID App Store Connect shows for the version")
        publish(sys.argv[1])
    except (Failure, subprocess.CalledProcessError) as error:
        detail = error.stderr.decode().strip() if isinstance(error, subprocess.CalledProcessError) and error.stderr else ""
        print(f"{error} {detail}".strip(), file=sys.stderr)
        sys.exit(1)
