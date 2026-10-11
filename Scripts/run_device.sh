#!/usr/bin/env bash
#
# run_device.sh — build, install and launch Memora on a connected iPhone/iPad.
#
# Everything this script can decide for itself, it decides: which device is
# attached, which signing team the login keychain holds, and which LAN address
# the phone must use to reach the Wrangler dev server on this Mac.
#
# Three prerequisites can only be granted by a human, so the script checks each
# one and explains the fix rather than failing with a signing error:
#
#   1. An Apple ID added in Xcode > Settings > Accounts (issues the certificate)
#   2. Developer Mode enabled on the device (Settings > Privacy & Security)
#   3. The device unlocked and paired/trusted with this Mac
#
# Usage:
#   Scripts/run_device.sh                 # build, install, launch
#   Scripts/run_device.sh --device NAME   # pick a device by name or UDID
#   Scripts/run_device.sh --release       # Release configuration (Prod backend)
#   Scripts/run_device.sh --build-only    # stop after building
#   Scripts/run_device.sh --no-launch     # install but do not launch
#   Scripts/run_device.sh --personal      # sign with your free personal team
#                                         # (no WeatherKit/iCloud entitlements;
#                                         # uses the deployed backend, not this Mac)

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
OVERRIDES="Config/LocalOverrides.xcconfig"
CONFIGURATION="Debug"
DEVICE_HINT=""
DO_INSTALL=1
DO_LAUNCH=1
PERSONAL=0
PERSONAL_TEAM="${MEMORA_PERSONAL_TEAM_ID:-7L7M7D7VL7}"

while [ $# -gt 0 ]; do
    case "$1" in
        --device)     DEVICE_HINT="${2:-}"; shift 2 ;;
        --release)    CONFIGURATION="Release"; shift ;;
        --staging)    CONFIGURATION="Staging"; shift ;;
        --build-only) DO_INSTALL=0; DO_LAUNCH=0; shift ;;
        --no-launch)  DO_LAUNCH=0; shift ;;
        --personal)   PERSONAL=1; shift ;;
        -h|--help)    sed -n '3,25p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 64 ;;
    esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\n\033[31merror:\033[0m %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 1. Signing team, read out of the Apple Development certificate.
#
# The team ID is the OU field of the certificate subject. An explicit
# DEVELOPMENT_TEAM in LocalOverrides.xcconfig, or MEMORA_TEAM_ID in the
# environment, takes precedence.
# ---------------------------------------------------------------------------
step "Resolving signing team"

TEAM="${MEMORA_TEAM_ID:-}"
# A free personal team installs on any device you plug in without touching
# the client's Apple Developer account. It cannot carry WeatherKit or iCloud,
# so the build below is signed without entitlements (weather then comes from
# Open-Meteo, as in every development build).
[ "$PERSONAL" = 1 ] && TEAM="$PERSONAL_TEAM"

if [ -z "$TEAM" ] && [ -f "$OVERRIDES" ]; then
    TEAM="$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*//p' "$OVERRIDES" | tail -1 | tr -d '[:space:]')"
fi

# Xcode records every signed-in team here as soon as the Apple ID is added,
# which is earlier than the certificate appears — a fresh account has a usable
# team ID before it has ever signed anything.
if [ -z "$TEAM" ]; then
    TEAM="$(plutil -p "$HOME/Library/Preferences/com.apple.dt.Xcode.plist" 2>/dev/null \
            | sed -n 's/.*"teamID" *=> *"\([A-Z0-9]*\)".*/\1/p' | head -1)"
fi

if [ -z "$TEAM" ]; then
    CN="$(security find-identity -v -p codesigning 2>/dev/null \
          | sed -n 's/.*"\(Apple Develop[^"]*\)".*/\1/p' | head -1)"
    if [ -n "$CN" ]; then
        TEAM="$(security find-certificate -c "$CN" -p 2>/dev/null \
                | openssl x509 -noout -subject 2>/dev/null \
                | tr ',/' '\n\n' | sed -n 's/.*OU[[:space:]]*=[[:space:]]*//p' | head -1 | tr -d '[:space:]')"
    fi
fi

if [ -z "$TEAM" ]; then
    fail "no Apple Development certificate found in the login keychain.

Open Xcode > Settings… > Accounts, press +, and sign in with your Apple ID.
Xcode issues the development certificate as soon as the account is added; a
free Apple ID is enough to run on your own device.

Then select the Memora target > Signing & Capabilities and pick your team once,
or put the Team ID in $OVERRIDES:

    DEVELOPMENT_TEAM = ABCDE12345"
fi
echo "team: $TEAM"

# ---------------------------------------------------------------------------
# 2. The connected device.
# ---------------------------------------------------------------------------
step "Looking for a connected device"

DEVICES_JSON="$(mktemp -t memora-devices)"
trap 'rm -f "$DEVICES_JSON"' EXIT
xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null 2>&1 \
    || fail "xcrun devicectl failed. Is Xcode installed and xcode-select pointed at it?"

read -r UDID DEV_NAME DEV_OS DEV_MODE DEV_STATE <<EOF
$(HINT="$DEVICE_HINT" python3 - "$DEVICES_JSON" <<'PY'
import json, os, sys

hint = (os.environ.get("HINT") or "").lower()
with open(sys.argv[1]) as fh:
    devices = json.load(fh).get("result", {}).get("devices", [])

candidates = []
for d in devices:
    props = d.get("deviceProperties", {})
    hw = d.get("hardwareProperties", {})
    if hw.get("platform") not in ("iOS", "iPadOS", None):
        continue
    name = props.get("name", "device")
    udid = d.get("identifier", "")
    os_ver = props.get("osVersionNumber", "?")
    mode = "enabled" if props.get("developerModeStatus") == "enabled" else props.get("developerModeStatus", "unknown")
    state = d.get("connectionProperties", {}).get("tunnelState", "unknown")
    if hint and hint not in name.lower() and hint not in udid.lower():
        continue
    # A device that is listed but unreachable sorts last, so a genuinely
    # connected one always wins when several are remembered.
    candidates.append((udid, name, os_ver, mode, state))
candidates.sort(key=lambda c: 0 if c[4] == "connected" else 1)

if not candidates:
    sys.exit(0)
udid, name, os_ver, mode, state = candidates[0]
print(udid, name.replace(" ", "_"), os_ver, mode, state)
PY
)
EOF

[ -n "${UDID:-}" ] || fail "no connected iPhone or iPad found.

Connect the device by cable, unlock it, and tap Trust when it asks whether to
trust this computer. \`xcrun devicectl list devices\` should then list it."

echo "device: ${DEV_NAME//_/ }  (iOS $DEV_OS, $UDID)"

if [ "${DEV_STATE:-}" != "connected" ]; then
    fail "${DEV_NAME//_/ } is listed but not reachable (state: ${DEV_STATE:-unknown}).

The Mac remembers the device once it has been paired, so it keeps appearing
here after it goes away. Reconnect the cable (or rejoin the same Wi-Fi for a
wireless pair), unlock the screen, and leave it unlocked while this runs —
a locked device drops the connection mid-install.

\`xcrun devicectl list devices\` should read \"connected\" before retrying."
fi

if [ "$DEV_MODE" != "enabled" ]; then
    fail "Developer Mode is $DEV_MODE on ${DEV_NAME//_/ }.

On the device: Settings > Privacy & Security > Developer Mode > On, then let it
restart and confirm after unlocking. If the toggle is not there yet, keep the
device plugged in and open Xcode once — the row appears after the Mac has tried
to talk to the device as a development target. Then re-run this script."
fi

# ---------------------------------------------------------------------------
# 3. LAN address for the local backend.
#
# On a physical device 127.0.0.1 is the device itself, so a Debug build has to
# be pointed at this Mac's address on the current network — which changes with
# the network. Rewrite it on every run.
# ---------------------------------------------------------------------------
if [ "$CONFIGURATION" = "Debug" ] && [ "$PERSONAL" = 1 ]; then
    # Testing on someone's device, away from a dev server: use the deployed
    # Worker, passed on the command line so LocalOverrides is left alone.
    BACKEND_SETTING="MemoraAPIBaseURL=https://memora-api.memora-worker.workers.dev"
    echo "backend: https://memora-api.memora-worker.workers.dev (deployed)"
elif [ "$CONFIGURATION" = "Debug" ]; then
    step "Pointing the Debug build at this Mac"

    LAN_IP=""
    for iface in $(networksetup -listallhardwareports 2>/dev/null | awk '/Device/{print $2}'); do
        LAN_IP="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
        [ -n "$LAN_IP" ] && break
    done

    if [ -z "$LAN_IP" ]; then
        echo "no LAN address found; leaving $OVERRIDES untouched (Daily Summary will not reach the backend)"
    else
        # `$()` stops xcconfig from treating // as the start of a comment.
        URL_LINE="MemoraAPIBaseURL[config=Debug] = http:/\$()/$LAN_IP:8787"
        if [ -f "$OVERRIDES" ] && grep -q '^MemoraAPIBaseURL' "$OVERRIDES"; then
            /usr/bin/sed -i '' "s|^MemoraAPIBaseURL.*|$URL_LINE|" "$OVERRIDES"
        else
            printf '\n%s\n' "$URL_LINE" >> "$OVERRIDES"
        fi
        echo "backend: http://$LAN_IP:8787"
        if ! curl -fsS -m 2 "http://$LAN_IP:8787/api/v1/health" >/dev/null 2>&1; then
            echo "note: nothing is answering there yet. In a second terminal:"
            echo "        cd $ROOT/backend && npm run dev:lan"
            echo "      (plain \`npm run dev\` binds loopback only, which the phone cannot reach)"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 4. Build.
# ---------------------------------------------------------------------------
step "Building Memora ($CONFIGURATION) for the device"

DERIVED="$ROOT/build/device"
PERSONAL_SETTINGS=()
if [ "$PERSONAL" = 1 ]; then
    PERSONAL_SETTINGS=(CODE_SIGN_ENTITLEMENTS= CODE_SIGN_STYLE=Automatic)
    [ -n "${BACKEND_SETTING:-}" ] && PERSONAL_SETTINGS+=("$BACKEND_SETTING")
fi
xcodebuild \
    -project Memora.xcodeproj \
    -scheme Memora \
    -configuration "$CONFIGURATION" \
    -destination "id=$UDID" \
    -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$TEAM" \
    ${PERSONAL_SETTINGS[@]+"${PERSONAL_SETTINGS[@]}"} \
    build

APP="$(/bin/ls -d "$DERIVED/Build/Products/$CONFIGURATION-iphoneos/Memora.app" 2>/dev/null || true)"
[ -n "$APP" ] || fail "build finished but Memora.app was not found under $DERIVED"

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
echo "built: $APP  ($BUNDLE_ID)"

[ "$DO_INSTALL" = 1 ] || exit 0

# ---------------------------------------------------------------------------
# 5. Install and launch.
# ---------------------------------------------------------------------------
step "Installing on ${DEV_NAME//_/ }"
xcrun devicectl device install app --device "$UDID" "$APP"

if [ "$DO_LAUNCH" = 1 ]; then
    step "Launching"
    xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE_ID"
    echo
    echo "If iOS refuses to open it, the signing certificate needs one manual trust:"
    echo "  Settings > General > VPN & Device Management > Developer App > Trust"
fi
