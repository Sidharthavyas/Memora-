#!/bin/bash
#
# upload_testflight.sh
#
# Signs, archives and uploads Memora to App Store Connect (TestFlight), using
# an App Store Connect API key instead of an Apple ID signed into Xcode.
#
#   Scripts/upload_testflight.sh
#
# What it does, in order:
#   1. Makes sure this Mac has an "Apple Distribution" signing identity for the
#      team. The first run creates one: the private key is generated here and
#      never leaves this Mac; only the signing request goes to Apple.
#   2. Creates a fresh App Store provisioning profile for com.memora.notebook,
#      so capabilities enabled on the App ID since the last run are included.
#   3. Archives the Release build signed with that identity and profile.
#   4. Exports the .ipa and uploads it. It appears under TestFlight after
#      Apple finishes processing (usually 10–30 minutes).
#
# Before each new upload, raise CURRENT_PROJECT_VERSION in Config/Base.xcconfig:
# App Store Connect refuses a build number it has already seen. Or pass
# --auto-build-number to use one more than the highest build Apple already has
# (what the GitHub Actions workflow does).
#
# Keychain: the login keychain by default; set SIGNING_KEYCHAIN to use another
# (CI creates a temporary one). If the certificate files exist in
# ~/.appstoreconnect/signing but the identity is not in the keychain — a fresh
# CI machine — it is imported from those files instead of creating a new
# certificate (a team may only have a few).
#
# The API key is a secret. It lives in ~/.appstoreconnect/private_keys/, never
# in this repository. Override the defaults below with environment variables:
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
#

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

TEAM_ID=53994K4L4U
BUNDLE_ID=com.memora.notebook
APP_ID=6820574339   # App Store Connect "Memora Noter"
SCHEME=Memora
# Each run's profile gets its own name. Xcode tidies its profiles folder in
# the background and, given two profiles with the same name, keeps the older
# one — which silently deleted the fresh profile before the archive could use it.
PROFILE_PREFIX="Memora App Store (upload script)"
PROFILE_NAME="$PROFILE_PREFIX $(date +%Y%m%d-%H%M%S)"

ASC_KEY_ID=${ASC_KEY_ID:-5CX537694B}
ASC_ISSUER_ID=${ASC_ISSUER_ID:-4df549c9-bd56-407d-9fe1-1a66c0c5c8b1}
ASC_KEY_PATH=${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}

SIGN_DIR=$HOME/.appstoreconnect/signing
AUTO_BUILD=0
for arg in "$@"; do
    case $arg in
        --auto-build-number) AUTO_BUILD=1 ;;
        *) echo "unknown option: $arg" >&2; exit 64 ;;
    esac
done
KEYCHAIN=${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}

WORK=$(mktemp -d -t memora-upload)
trap 'rm -rf "$WORK"' EXIT

export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\n\033[31mERROR:\033[0m %s\n' "$1" >&2; exit 1; }

[ -f "$ASC_KEY_PATH" ] || fail "API key not found at $ASC_KEY_PATH"
[ -d "$DEVELOPER_DIR" ] || fail "Xcode not found at $DEVELOPER_DIR"

# ---------------------------------------------------------------------------
# App Store Connect API helper (JWT signed with the .p8 key via openssl)
# ---------------------------------------------------------------------------

cat > "$WORK/asc.py" <<'PY'
import base64, json, os, subprocess, sys, time, urllib.request, urllib.error

KEY_ID = os.environ["ASC_KEY_ID"]
ISSUER = os.environ["ASC_ISSUER_ID"]
KEY = os.environ["ASC_KEY_PATH"]

def b64(b): return base64.urlsafe_b64encode(b).rstrip(b"=")

def der_to_raw(der):
    i = 2 if not der[1] & 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        length = der[i + 1]
        out += der[i + 2:i + 2 + length].lstrip(b"\0").rjust(32, b"\0")
        i += 2 + length
    return out

def token():
    now = int(time.time())
    head = b64(json.dumps({"alg": "ES256", "kid": KEY_ID, "typ": "JWT"}).encode())
    body = b64(json.dumps({"iss": ISSUER, "iat": now, "exp": now + 900,
                           "aud": "appstoreconnect-v1"}).encode())
    msg = head + b"." + body
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", KEY],
                         input=msg, capture_output=True, check=True).stdout
    return (msg + b"." + b64(der_to_raw(sig))).decode()

def call(method, path, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path,
                                 data=data, method=method,
                                 headers={"Authorization": "Bearer " + token(),
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            text = r.read()
            return json.loads(text) if text else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        sys.exit(f"App Store Connect API {method} {path} failed ({e.code}): {detail}")

def create_certificate(csr_path, out_path):
    csr = open(csr_path).read()
    d = call("POST", "/v1/certificates", {"data": {"type": "certificates", "attributes": {
        "certificateType": "DISTRIBUTION", "csrContent": csr}}})
    open(out_path, "wb").write(base64.b64decode(d["data"]["attributes"]["certificateContent"]))
    print(d["data"]["id"])

def certificate_id(cer_path):
    mine = open(cer_path, "rb").read()
    d = call("GET", "/v1/certificates?limit=200")
    for c in d["data"]:
        if base64.b64decode(c["attributes"]["certificateContent"]) == mine:
            print(c["id"]); return
    sys.exit("The local distribution certificate is not registered with the team "
             "(it may have been revoked). Delete ~/.appstoreconnect/signing and run again.")

def create_profile(bundle, name, cert_id, out_path, prefix):
    d = call("GET", f"/v1/bundleIds?filter[identifier]={bundle}")
    match = [b for b in d["data"] if b["attributes"]["identifier"] == bundle]
    if not match:
        sys.exit(f"No App ID {bundle} is registered for this team.")
    bundle_rid = match[0]["id"]
    # Replace the profile this script made last time, so the team does not
    # collect one stale profile per upload.
    old = call("GET", "/v1/profiles?limit=200")
    for p in old.get("data", []):
        if p["attributes"]["name"].startswith(prefix):
            call("DELETE", f"/v1/profiles/{p['id']}")
    d = call("POST", "/v1/profiles", {"data": {"type": "profiles",
        "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bundle_rid}},
            "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})
    open(out_path, "wb").write(base64.b64decode(d["data"]["attributes"]["profileContent"]))
    print(d["data"]["attributes"]["uuid"])

def latest_build_number(app_id):
    """Highest numeric CFBundleVersion App Store Connect has for the app."""
    d = call("GET", f"/v1/builds?filter[app]={app_id}&limit=200&fields[builds]=version")
    numbers = [int(b["attributes"]["version"]) for b in d.get("data", [])
               if str(b["attributes"].get("version", "")).isdigit()]
    print(max(numbers) if numbers else 0)

import urllib.parse
if __name__ == "__main__":
    globals()[sys.argv[1]](*sys.argv[2:])
PY

asc() { ASC_KEY_ID=$ASC_KEY_ID ASC_ISSUER_ID=$ASC_ISSUER_ID ASC_KEY_PATH=$ASC_KEY_PATH python3 "$WORK/asc.py" "$@"; }

# ---------------------------------------------------------------------------
# 1. Distribution identity
# ---------------------------------------------------------------------------

step "Checking the Apple Distribution signing identity"

mkdir -p "$SIGN_DIR"
chmod 700 "$SIGN_DIR"
CER=$SIGN_DIR/distribution.cer

import_identity() {
    # Apple's intermediate certificate, without which the identity is not trusted.
    curl -fsSL -o "$WORK/AppleWWDRCAG3.cer" https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer
    security import "$WORK/AppleWWDRCAG3.cer" -k "$KEYCHAIN" >/dev/null 2>&1 || true

    # Bundle key + certificate and import, allowing codesign to use the key
    # without a prompt.
    P12_PASS=$(openssl rand -hex 16)
    openssl x509 -inform DER -in "$CER" -out "$WORK/distribution.pem"
    openssl pkcs12 -export -legacy -inkey "$SIGN_DIR/distribution.key" -in "$WORK/distribution.pem" \
        -out "$WORK/distribution.p12" -passout "pass:$P12_PASS" 2>/dev/null \
      || openssl pkcs12 -export -inkey "$SIGN_DIR/distribution.key" -in "$WORK/distribution.pem" \
        -out "$WORK/distribution.p12" -passout "pass:$P12_PASS"
    security import "$WORK/distribution.p12" -k "$KEYCHAIN" \
        -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security
    # On a CI keychain, let codesign use the key without a UI prompt.
    if [ -n "${SIGNING_KEYCHAIN_PASSWORD:-}" ]; then
        security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
            -k "$SIGNING_KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
    fi
}

if [ ! -f "$CER" ]; then
    echo "None yet. Creating one for team $TEAM_ID (first run only)."
    openssl genrsa -out "$SIGN_DIR/distribution.key" 2048 2>/dev/null
    chmod 600 "$SIGN_DIR/distribution.key"
    openssl req -new -key "$SIGN_DIR/distribution.key" -out "$SIGN_DIR/distribution.csr" \
        -subj "/CN=Memora Distribution/C=IN"
    asc create_certificate "$SIGN_DIR/distribution.csr" "$CER" >/dev/null
    import_identity
fi

CERT_ID=$(asc certificate_id "$CER")
IDENTITY_SHA=$(openssl x509 -inform DER -in "$CER" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
# A fresh machine (CI) has the certificate files but not the identity.
if ! security find-identity -v -p codesigning | grep -q "$IDENTITY_SHA"; then
    [ -f "$SIGN_DIR/distribution.key" ] || fail "distribution.key is missing from $SIGN_DIR"
    echo "Importing the existing distribution certificate into $KEYCHAIN"
    import_identity
fi
security find-identity -v -p codesigning | grep -q "$IDENTITY_SHA" \
    || fail "The distribution certificate exists but is not usable in the login keychain. Open Keychain Access and check 'Apple Distribution' has its private key."
echo "Using Apple Distribution identity $IDENTITY_SHA"

# ---------------------------------------------------------------------------
# 2. Provisioning profile
# ---------------------------------------------------------------------------

step "Creating the App Store provisioning profile"

PROFILE=$WORK/profile.mobileprovision
PROFILE_UUID=$(asc create_profile "$BUNDLE_ID" "$PROFILE_NAME" "$CERT_ID" "$PROFILE" "$PROFILE_PREFIX")

PROFILE_DIRS=("$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
              "$HOME/Library/MobileDevice/Provisioning Profiles")

# Remove earlier runs' profiles from this Mac, then install the new one.
for dir in "${PROFILE_DIRS[@]}"; do
    mkdir -p "$dir"
    for f in "$dir"/*.mobileprovision; do
        [ -e "$f" ] || continue
        name=$(security cms -D -i "$f" 2>/dev/null | plutil -extract Name raw -o - - 2>/dev/null || true)
        case $name in "$PROFILE_PREFIX"*) rm -f "$f" ;; esac
    done
    cp "$PROFILE" "$dir/$PROFILE_UUID.mobileprovision"
done
sleep 2
[ -f "${PROFILE_DIRS[0]}/$PROFILE_UUID.mobileprovision" ] \
    || fail "Xcode removed the new provisioning profile from ${PROFILE_DIRS[0]}. Quit Xcode and run again."

# Every entitlement the build asks for must be in the profile, or the export
# fails much later with a less helpful message.
ENTITLEMENTS=$(xcodebuild -showBuildSettings -scheme "$SCHEME" -configuration Release 2>/dev/null \
    | sed -n 's/^ *CODE_SIGN_ENTITLEMENTS = //p' | head -1)
security cms -D -i "$PROFILE" > "$WORK/profile.plist"
# plutil key paths split on dots, and entitlement names are full of them, so
# the comparison is done in Python.
MISSING=$(python3 - "$ROOT/$ENTITLEMENTS" "$WORK/profile.plist" <<'PY'
import plistlib, sys
wanted = plistlib.load(open(sys.argv[1], "rb"))
granted = plistlib.load(open(sys.argv[2], "rb")).get("Entitlements", {})
print(" ".join(k for k in wanted if k not in granted))
PY
)
for key in $MISSING; do
    case $key in
      com.apple.developer.weatherkit)
        fail "The App ID $BUNDLE_ID does not have WeatherKit enabled. On developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > $BUNDLE_ID, tick WeatherKit on BOTH the Capabilities and App Services tabs, Save, then run this script again." ;;
      com.apple.developer.icloud-*)
        fail "The App ID $BUNDLE_ID does not have iCloud (with its container) enabled, but iCloud sync is switched on in Config/Base.xcconfig." ;;
      *)
        fail "The App ID $BUNDLE_ID is missing the capability for entitlement $key." ;;
    esac
done
echo "Profile $PROFILE_UUID covers every entitlement the build needs."

# ---------------------------------------------------------------------------
# 3. Archive
# ---------------------------------------------------------------------------

# The values the build will actually use, not what one config file says: a
# target-level setting in the project file once overrode Base.xcconfig and
# uploaded build 1 while this script announced build 2.
SETTINGS=$(xcodebuild -showBuildSettings -scheme "$SCHEME" -configuration Release 2>/dev/null)
BUILD=$(printf '%s\n' "$SETTINGS" | sed -n 's/^ *CURRENT_PROJECT_VERSION = //p' | head -1)
VERSION=$(printf '%s\n' "$SETTINGS" | sed -n 's/^ *MARKETING_VERSION = //p' | head -1)
if [ "$AUTO_BUILD" = 1 ]; then
    LATEST=$(asc latest_build_number "$APP_ID")
    NEXT=$((LATEST + 1))
    [ "$NEXT" -gt "$BUILD" ] && BUILD=$NEXT
    echo "App Store Connect's highest build is $LATEST; using $BUILD"
fi
step "Archiving Memora $VERSION ($BUILD)"

ARCHIVE=$WORK/Memora.xcarchive
xcodebuild archive \
    -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" \
    -derivedDataPath "$WORK/DerivedData" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CURRENT_PROJECT_VERSION="$BUILD" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$IDENTITY_SHA" \
    PROVISIONING_PROFILE_SPECIFIER="$PROFILE_UUID" \
    > "$WORK/archive.log" 2>&1 \
  || { grep -E "error:" "$WORK/archive.log" | sort -u >&2; fail "Archive failed."; }
echo "Archived."

# ---------------------------------------------------------------------------
# 4. Export and upload
# ---------------------------------------------------------------------------

step "Exporting the .ipa"

cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>teamID</key><string>$TEAM_ID</string>
    <key>signingStyle</key><string>manual</string>
    <key>signingCertificate</key><string>$IDENTITY_SHA</string>
    <key>provisioningProfiles</key>
    <dict><key>$BUNDLE_ID</key><string>$PROFILE_UUID</string></dict>
    <key>uploadSymbols</key><true/>
    <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$WORK/ExportOptions.plist" \
    -exportPath "$WORK/export" \
    > "$WORK/export.log" 2>&1 \
  || { grep -E "error" "$WORK/export.log" | sort -u >&2; fail "Export failed."; }
IPA=$(ls "$WORK"/export/*.ipa)

# Keep a copy of what was uploaded, outside the repository.
OUT=$HOME/Desktop/Memora-builds
mkdir -p "$OUT"
cp "$IPA" "$OUT/Memora-$VERSION-$BUILD.ipa"
echo "Saved $OUT/Memora-$VERSION-$BUILD.ipa"

step "Uploading to App Store Connect"

# altool finds the key by ID in ~/.appstoreconnect/private_keys/.
xcrun altool --upload-app -f "$IPA" -t ios \
    --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" \
  || fail "Upload failed. If it says the build number was already used, raise CURRENT_PROJECT_VERSION in Config/Base.xcconfig and run again."

step "Done"
echo "Memora $VERSION ($BUILD) is uploaded. It appears in App Store Connect > Memora Noter > TestFlight"
echo "once Apple finishes processing it (usually 10–30 minutes; you'll get an email)."
