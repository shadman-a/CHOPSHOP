"""CHOPSHOP TestFlight build numbering and read-only processing checks."""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"
APP = "6847446523"


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def token():
    now = int(time.time())
    key_id, issuer = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"]
    encode = lambda value: b64(json.dumps(value, separators=(",", ":")).encode())
    message = encode({"alg": "ES256", "kid": key_id, "typ": "JWT"}) + b"." + encode(
        {"iss": issuer, "iat": now, "exp": now + 300, "aud": "appstoreconnect-v1"})
    der = subprocess.check_output(["openssl", "dgst", "-sha256", "-sign", sys.argv[2]], input=message)
    # ES256 expects unsigned fixed-width R || S, not OpenSSL's DER encoding.
    if len(der) < 8 or der[0] != 0x30 or der[1] != len(der) - 2:
        raise SystemExit("Unexpected P-256 signature format")
    raw, pos = b"", 2
    for _ in range(2):
        if der[pos] != 2:
            raise SystemExit("Unexpected P-256 signature integer")
        end = pos + 2 + der[pos + 1]
        raw += int.from_bytes(der[pos + 2:end], "big").to_bytes(32, "big")
        pos = end
    return (message + b"." + b64(raw)).decode()


def request(path, data=None):
    url = API + path if path.startswith("/") else path
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https" or parsed.netloc != "api.appstoreconnect.apple.com":
        raise SystemExit("Unexpected App Store Connect pagination URL")
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + token(),
                                                 "Content-Type": "application/json"},
                                 data=None if data is None else json.dumps(data).encode())
    try:
        with urllib.request.urlopen(req, timeout=25) as response:
            content = response.read()
            return json.loads(content) if content else {}
    except urllib.error.HTTPError as error:
        raise SystemExit(f"App Store Connect returned HTTP {error.code} for {parsed.path}") from None


def items(path, params=None):
    if params:
        path += "?" + urllib.parse.urlencode(params)
    while path:
        response = request(path)
        yield from response["data"]
        path = (response.get("links") or {}).get("next")


def preflight():
    app = request(f"/v1/apps/{APP}")["data"]
    if app["attributes"]["bundleId"] != "com.shadmanahmed.ChopShop":
        raise SystemExit("Unexpected bundle identifier")
    versions = []
    for upload in items(f"/v1/apps/{APP}/buildUploads", {"limit": 200}):
        a = upload["attributes"]
        if a.get("platform") == "IOS":
            versions.append(a["cfBundleVersion"])
    for build in items(f"/v1/apps/{APP}/builds", {"limit": 200}):
        versions.append(build["attributes"]["version"])
    # A legacy dotted version is treated conservatively by its major component.
    print(max(int(os.environ["GITHUB_RUN_NUMBER"]),
              1 + max((int(x.split(".")[0]) for x in versions), default=0)))


def verify(version, number):
    for attempt in range(20):
        builds = items("/v1/builds", {"filter[app]": APP, "filter[version]": number})
        build = None
        for candidate in builds:
            release = request(f"/v1/builds/{candidate['id']}/preReleaseVersion")["data"]
            if release and release["attributes"].get("version") == version and release["attributes"].get("platform") == "IOS":
                build = candidate
                break
        if build:
            attributes = build["attributes"]
            state = attributes["processingState"]
            if state in ("FAILED", "INVALID") or attributes.get("expired"):
                raise SystemExit(f"Apple marked build {number} as {state} or expired")
            if state == "VALID":
                print(f"Verified CHOPSHOP iOS {version} ({number}) processed in App Store Connect.")
                return
        if attempt < 19:
            time.sleep(20)
    raise SystemExit(f"Apple processing not verified yet for CHOPSHOP {version} ({number}); upload already attempted successfully.")


if __name__ == "__main__":
    if sys.argv[1] == "preflight":
        preflight()
    elif sys.argv[1] == "verify":
        verify(*sys.argv[3:])
    else:
        raise SystemExit("Expected preflight or verify")
