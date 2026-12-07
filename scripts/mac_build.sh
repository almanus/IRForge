#!/bin/bash
# Builds IRForge on a Mac.
#
#   ./scripts/mac_build.sh          build the code database, generate the project, open Xcode
#   ./scripts/mac_build.sh ipa      same, then archive and export a signed build/IRForge.ipa
#   ./scripts/mac_build.sh test     run the unit tests on a simulator
#
# Optional environment variables:
#   DEVELOPMENT_TEAM   your 10-character Apple team ID (Xcode ▸ Settings ▸ Accounts); needed for "ipa"
#   BUNDLE_ID          defaults to com.<your username>.irforge (must be unique to your team)
#   INCLUDE_IRDB=1     also import probonopd/irdb (read its license first; see README)
set -euo pipefail
cd "$(dirname "$0")/.."

export BUNDLE_ID="${BUNDLE_ID:-com.$(id -un | tr -cd '[:alnum:]').irforge}"
export DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
MODE="${1:-open}"

step() { printf '\n\033[1;35m▶ %s\033[0m\n' "$1"; }

step "Checking tools"
if ! xcode-select -p >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
    echo "Install Xcode from the App Store, open it once, then run: sudo xcode-select -s /Applications/Xcode.app"
    exit 1
fi
xcodebuild -version | head -1
if ! command -v xcodegen >/dev/null; then
    if command -v brew >/dev/null; then
        brew install xcodegen
    else
        echo "Install Homebrew (https://brew.sh) and re-run, or: brew install xcodegen"
        exit 1
    fi
fi

step "Fetching code databases"
mkdir -p .cache
if [ -d .cache/Flipper-IRDB/.git ]; then
    git -C .cache/Flipper-IRDB pull --ff-only -q || true
else
    git clone --depth 1 -q https://github.com/Lucaslhm/Flipper-IRDB .cache/Flipper-IRDB
fi
IRDB_ARG=()
if [ "${INCLUDE_IRDB:-0}" = "1" ]; then
    [ -d .cache/irdb/.git ] || git clone --depth 1 -q https://github.com/probonopd/irdb .cache/irdb
    IRDB_ARG=(--irdb .cache/irdb)
fi

step "Testing encoders and building codes.sqlite"
python3 tools/test_irproto.py >/dev/null && echo "encoder tests passed"
python3 tools/build_db.py --flipper .cache/Flipper-IRDB "${IRDB_ARG[@]+"${IRDB_ARG[@]}"}" --out App/Resources/codes.sqlite

step "Generating IRForge.xcodeproj (bundle id $BUNDLE_ID)"
xcodegen generate --quiet

case "$MODE" in
open)
    open IRForge.xcodeproj
    cat <<'EOF'

Xcode is opening. To install on your iPhone:
  1. Plug the iPhone in (or same Wi-Fi after the first time) and pick it in the device menu at the top.
  2. IRForge target ▸ Signing & Capabilities ▸ Team: choose your developer account.
  3. Press ⌘R. First run only: on the iPhone allow Developer Mode
     (Settings ▸ Privacy & Security ▸ Developer Mode) and trust the developer if asked.
EOF
    ;;
ipa)
    if [ -z "$DEVELOPMENT_TEAM" ]; then
        echo "Set DEVELOPMENT_TEAM=<your team id> for a signed IPA (Xcode ▸ Settings ▸ Accounts ▸ your team)."
        exit 1
    fi
    step "Archiving"
    rm -rf build/IRForge.xcarchive build/export
    xcodebuild archive -project IRForge.xcodeproj -scheme IRForge -configuration Release \
        -destination 'generic/platform=iOS' -archivePath build/IRForge.xcarchive \
        -allowProvisioningUpdates -quiet
    step "Exporting IPA"
    xcodebuild -exportArchive -archivePath build/IRForge.xcarchive \
        -exportOptionsPlist scripts/ExportOptions.plist -exportPath build/export \
        -allowProvisioningUpdates -quiet
    cp build/export/*.ipa build/IRForge.ipa
    echo "Signed IPA: $(pwd)/build/IRForge.ipa"
    echo "Install it with Apple Configurator, Xcode ▸ Window ▸ Devices, or Sideloadly."
    ;;
test)
    SIM=$(xcrun simctl list devices available -j | python3 -c "
import json, sys
devs = json.load(sys.stdin)['devices']
ios = [(r, d) for r, ds in devs.items() if 'iOS' in r for d in ds if d['name'].startswith('iPhone')]
ios.sort(key=lambda x: x[0])
print(ios[-1][1]['udid'])")
    xcodebuild test -project IRForge.xcodeproj -scheme IRForge -destination "id=$SIM" CODE_SIGNING_ALLOWED=NO -quiet
    echo "All tests passed."
    ;;
*)
    echo "Unknown mode: $MODE (use: open | ipa | test)"
    exit 1
    ;;
esac
