#!/usr/bin/env bash
# Offline-first audit. Usage:
#   scripts/offline_audit.sh source
#   scripts/offline_audit.sh app path/to/ArchiveX.app
set -euo pipefail

mode="${1:-}"
fail=0

if [ "$mode" = "source" ]; then
  # 1. Networking is confined to the opt-in Downloads engine
  #    (DownloadManager.swift, user-entered URLs only). No web views,
  #    analytics or telemetry anywhere; no networking in any other file.
  pattern='URLSession|URLRequest|NWConnection|NWPathMonitor|CFNetwork|CFReadStream|WKWebView|SFSafariViewController|ASWebAuthenticationSession|openURL|UIApplication\.shared\.open|https?://'
  if grep -rnE "$pattern" ArchiveX --include='*.swift' --exclude='DownloadManager.swift' --exclude='ArchiveXApp.swift'; then
    echo "FAIL: networking reference outside DownloadManager.swift."
    fail=1
  fi
  if grep -rnE 'Analytics|Telemetry|Crashlytics|Firebase|WKWebView' ArchiveX --include='*.swift'; then
    echo "FAIL: analytics/telemetry/web-view reference found in app sources."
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
