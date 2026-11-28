#!/usr/bin/env bash
# Builds the iOS release and installs it on a USB-connected device.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/deploy_ios.sh ipad|iphone [--skip-build]

  ipad         install via Flutter's bundled ios-deploy (iOS 15)
  iphone       install via xcrun devicectl (iOS 17+)
  --skip-build reuse the existing build/ios-dd Release app

Env: DEVELOPMENT_TEAM, IPAD_UDID, IPHONE_UDID, FLUTTER_ROOT
USAGE
}

TARGET=""
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    ipad|iphone) TARGET="$arg" ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "Unknown argument: $arg" >&2; usage >&2; exit 2 ;;
  esac
done
if [[ -z "$TARGET" ]]; then usage >&2; exit 2; fi

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# CocoaPods crashes without a UTF-8 locale
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

if command -v flutter >/dev/null 2>&1; then
  FLUTTER="$(command -v flutter)"
  if [[ -z "${FLUTTER_ROOT:-}" ]]; then
    FLUTTER_ROOT="$(cd "$(dirname "$(realpath "$FLUTTER")")/.." && pwd)"
  fi
else
  FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/development/flutter}"
  FLUTTER="$FLUTTER_ROOT/bin/flutter"
fi
if [[ ! -x "$FLUTTER" ]]; then
  echo "flutter not found (looked in PATH and $FLUTTER)" >&2
  exit 1
fi
export FLUTTER_ROOT

SHA="$(git rev-parse --short HEAD)"
APP=build/ios-dd/Build/Products/Release-iphoneos/Runner.app

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  "$FLUTTER" pub get
  (cd ios && pod install)
  "$FLUTTER" build ios --release --config-only --dart-define=GIT_SHA="$SHA"

  xcb_filter() {
    if command -v xcbeautify >/dev/null 2>&1; then
      xcbeautify
    else
      grep -E "error:|warning:.*[Ss]ign|BUILD (SUCCEEDED|FAILED)" || true
    fi
  }
  # pipefail propagates xcodebuild's exit status through the filter
  xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
    -configuration Release -destination generic/platform=iOS \
    -derivedDataPath build/ios-dd -allowProvisioningUpdates \
    CODE_SIGN_STYLE=Automatic \
    DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-PQMW4AT355}" \
    CODE_SIGN_IDENTITY="Apple Development" \
    PROVISIONING_PROFILE_SPECIFIER= build 2>&1 | xcb_filter
fi

if [[ ! -d "$APP" ]]; then
  echo "Built app not found at $APP (run without --skip-build)" >&2
  exit 1
fi

case "$TARGET" in
  ipad)
    A="$FLUTTER_ROOT/bin/cache/artifacts"
    IOS_DEPLOY="$A/ios-deploy/ios-deploy"
    if [[ ! -x "$IOS_DEPLOY" ]]; then
      "$FLUTTER" precache --ios
    fi
    if [[ ! -x "$IOS_DEPLOY" ]]; then
      echo "ios-deploy not found at $IOS_DEPLOY" >&2
      exit 1
    fi
    DEVICE_NAME="iPad"
    deploy() {
      DYLD_LIBRARY_PATH="$A/libimobiledevice:$A/libusbmuxd:$A/libimobiledeviceglue:$A/libplist:$A/openssl" "$IOS_DEPLOY" "$@"
    }
    ID="${IPAD_UDID:-}"
    if [[ -z "$ID" ]]; then
      ID="$(deploy -c -t 5 2>&1 | sed -nE '/Found [0-9a-fA-F-]+ \(.*iPad/{s/.*Found ([0-9a-fA-F-]+) \(.*/\1/p;q;}' || true)"
    fi
    if [[ -z "$ID" ]]; then
      echo "No iPad found. Unlock it, reconnect the cable, and tap Trust This Computer." >&2
      exit 1
    fi
    # no --uninstall: keeps app data
    deploy --id "$ID" --bundle "$APP" 2>&1 | grep -v -E '^\[ *[0-9]+%\] Copying'
    ;;
  iphone)
    DEVICE_NAME="iPhone"
    ID="${IPHONE_UDID:-}"
    if [[ -z "$ID" ]]; then
      TMP="$(mktemp)"
      trap 'rm -f "$TMP"' EXIT
      xcrun devicectl list devices --json-output "$TMP" >/dev/null
      ID="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
for dev in d.get("result", {}).get("devices", []):
    hw = dev.get("hardwareProperties", {})
    cp = dev.get("connectionProperties", {})
    if (hw.get("deviceType") == "iPhone" and hw.get("reality") == "physical"
            and cp.get("pairingState") == "paired"):
        print(hw.get("udid", ""))
        break
' "$TMP")"
    fi
    if [[ -z "$ID" ]]; then
      echo "No paired physical iPhone found. Connect, unlock, and trust it." >&2
      exit 1
    fi
    xcrun devicectl device install app --device "$ID" "$APP"
    ;;
esac

echo "Installed commit $SHA on $DEVICE_NAME ($ID)"
