#!/usr/bin/env bash
# Offline-first audit. Usage:
#   scripts/offline_audit.sh source
#   scripts/offline_audit.sh app path/to/ArchiveX.app
set -euo pipefail

mode="${1:-}"
fail=0

if [ "$mode" = "source" ]; then
  # 1. No networking, web, analytics or URL-loading APIs in app sources.
  pattern='URLSession|URLRequest|NWConnection|NWPathMonitor|CFNetwork|CFReadStream|WKWebView|SFSafariViewController|ASWebAuthenticationSession|openURL|UIApplication\.shared\.open|Analytics|Telemetry|Crashlytics|Firebase|https?://'
  if grep -rnE "$pattern" ArchiveX --include='*.swift'; then
    echo "FAIL: networking or telemetry reference found in app sources."
    fail=1
  fi
  # 2. App icon present, 1024x1024, no alpha channel.
  icon="Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
  [ -f "$icon" ] || { echo "FAIL: missing $icon"; exit 1; }
  python3 - "$icon" <<'PY' || fail=1
import struct, sys
d = open(sys.argv[1], "rb").read()
assert d[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
w, h, depth, ctype = struct.unpack(">IIBB", d[16:26])
assert (w, h) == (1024, 1024), f"icon is {w}x{h}"
assert ctype in (0, 2), f"icon has alpha channel (color type {ctype})"
print("Icon OK: 1024x1024, no alpha")
PY

  # TEMP DIAGNOSTIC (remove after CI failure is identified): surface the
  # first build errors as workflow annotations, since logs need sign-in.
  if [ "${CI:-}" = "true" ] && command -v xcodebuild >/dev/null 2>&1; then
    echo "::warning title=diag-xcode::$(xcodebuild -version | tr '\n' ' ')"
    xcrun simctl list devices available 2>/dev/null | grep -i iphone | head -3 | while IFS= read -r line; do
      echo "::warning title=diag-sim::${line:0:200}"
    done
    xcodegen generate >/dev/null 2>&1 || echo "::error title=diag::xcodegen failed"
    xcodebuild -resolvePackageDependencies -project ArchiveX.xcodeproj -scheme ArchiveX >/dev/null 2>&1 \
      || echo "::error title=diag::package resolve failed"
    if ! xcodebuild build-for-testing -project ArchiveX.xcodeproj -scheme ArchiveX \
        -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DiagDerivedData \
        CODE_SIGNING_ALLOWED=NO > /tmp/diag-build.log 2>&1; then
      grep -E "error:|BUILD FAILED|The following build commands failed" /tmp/diag-build.log | head -15 | while IFS= read -r line; do
        clean=$(printf '%s' "$line" | tr -d '\r' | sed 's/%/%25/g')
        echo "::error title=diag-build::${clean:0:400}"
      done
    else
      echo "::warning title=diag-build::build-for-testing SUCCEEDED"
    fi
  fi
  [ "$fail" -eq 0 ] && echo "Source audit passed."
  exit "$fail"
fi

if [ "$mode" = "app" ]; then
  app="${2:?path to .app required}"
  [ -d "$app" ] || { echo "FAIL: $app not found"; exit 1; }
  plist="$app/Info.plist"
  # 3. No App Transport Security exceptions.
  if /usr/libexec/PlistBuddy -c "Print :NSAppTransportSecurity" "$plist" >/dev/null 2>&1; then
    echo "FAIL: NSAppTransportSecurity present in Info.plist"; fail=1
  fi
  # 4. Privacy manifest bundled.
  [ -f "$app/PrivacyInfo.xcprivacy" ] || { echo "FAIL: PrivacyInfo.xcprivacy missing from app"; fail=1; }
  # 5. App icon compiled into the asset catalog.
  [ -f "$app/Assets.car" ] || { echo "FAIL: Assets.car missing (icon not compiled)"; fail=1; }
  # 6. Every @rpath dependency must be bundled in the app (engines shipped inside).
  bin="$app/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
  echo "Linked libraries:"; otool -L "$bin"
  while read -r lib; do
    name="$(basename "$lib")"
    case "$lib" in
      @rpath/libswift*|@rpath/*XCTest*|@rpath/*Testing*) ;;  # Swift runtime/test shims
      @rpath/*)
        if ! find "$app/Frameworks" -name "$name*" 2>/dev/null | grep -q .; then
          echo "FAIL: $lib is not bundled in the app"; fail=1
        fi ;;
    esac
  done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}')
  [ "$fail" -eq 0 ] && echo "App audit passed."
  exit "$fail"
fi

echo "usage: $0 source | app <path.app>"; exit 2
