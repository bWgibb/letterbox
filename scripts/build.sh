#!/bin/bash
# Run this on the Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
B="$PWD/.build"; [[ "${1:-}" =~ ^(unit|check)$ ]] && B="$B/$1-build"   # so the unit and app tests can run side by side
mkdir -p "$B"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$sdk" ]] || sdk=$(xcrun --show-sdk-path)
flags=(-swift-version 6 -target arm64-apple-macos26.0 -sdk "$sdk" -O -whole-module-optimization -num-threads 8)
tflags=(-swift-version 6 -target arm64-apple-macos26.0 -sdk "$sdk" -Onone -j 8)   # test code compiles much faster this way. The core it tests is optimized as usual
# The core is only compiled again when it has changed.
core() {
  local now; now=$(cat Sources/MailCore/*.swift "$0" | shasum); [[ -f "$B/libMailCore.a" && "$(cat "$B/core.sum" 2>/dev/null)" = "$now" ]] && return; rm -f "$B/core.sum"
  swiftc "${flags[@]}" -parse-as-library -module-name MailCore -enable-testing -emit-module -emit-module-path "$B/MailCore.swiftmodule" -emit-library -static -o "$B/libMailCore.a" Sources/MailCore/*.swift; echo "$now" > "$B/core.sum"; }
link=(-I "$B" -L "$B" -lMailCore -lsqlite3)
bundle() { # bundle <app> <extra swiftc args...>
  local app="$1"; shift
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp scripts/Info.plist "$app/Contents/"; cp Resources/* "$app/Contents/Resources/"
  swiftc "${flags[@]}" "${link[@]}" -parse-as-library -module-name MailApp "$@" -o "$app/Contents/MacOS/letterbox"
}
case "${1:-build}" in
  unit) core; swiftc "${tflags[@]}" "${link[@]}" Tests/Support/*.swift Tests/Unit/*.swift -o "$B/unit"
    # All parts side by side, or just the one named: unit [basics|draft|composing|summary|later|recovery|polish|agent]
    if [[ -n "${2:-}" ]]; then exec "$B/unit" "$2"; fi
    parts=(basics draft composing summary later recovery polish agent); pids=(); for p in "${parts[@]}"; do "$B/unit" "$p" > "$B/unit-$p.txt" 2>&1 & pids+=($!); done
    bad=0; for i in "${!parts[@]}"; do wait "${pids[$i]}" || { bad=1; echo "unit ${parts[$i]}: FAILED or stopped"; }; cat "$B/unit-${parts[$i]}.txt"; done; exit $bad ;;
  check) core; swiftc "${tflags[@]}" "${link[@]}" -parse-as-library -typecheck -D DEMO Sources/MailApp/*.swift Tests/Support/*.swift Tests/App/*.swift ;;   # only whether the app compiles
  demo) core; bundle "$B/Letterbox Demo.app" -D DEMO Sources/MailApp/*.swift Tests/Support/*.swift Tests/App/*.swift
    # Its own ID, so the tests never touch Alex's saved settings.
    plutil -replace CFBundleIdentifier -string io.github.bwgibb.letterbox.demo "$B/Letterbox Demo.app/Contents/Info.plist"; plutil -remove CFBundleURLTypes "$B/Letterbox Demo.app/Contents/Info.plist"; rm -f "$B/Letterbox Demo.app/Contents/Resources/config.json"; codesign --force --sign - "$B/Letterbox Demo.app"; shift
    # Thirteen parts side by side, or just the one named: demo <folder> [reading|writing|composing|later|trouble|care|polish|agents|mishaps|steady|feel|leaves|play]
    run() { "$B/Letterbox Demo.app/Contents/MacOS/letterbox" "${1:-shots}" "$2" -ApplePersistenceIgnoreState YES 2>&1; }   # or macOS asks about reopening windows after a crash, and waits for an answer
    if [[ -n "${2:-}" ]]; then run "$1" "$2"; exit; fi
    parts=(reading writing composing later trouble care polish agents mishaps steady feel leaves play); pids=(); for p in "${parts[@]}"; do run "${1:-}" "$p" > "$B/demo-$p.txt" & pids+=($!); done
    bad=0; for i in "${!parts[@]}"; do wait "${pids[$i]}" || bad=1; cat "$B/demo-${parts[$i]}.txt"; done; exit $bad ;;
  play) core; app="$HOME/Applications/Letterbox Test.app"   # made-up mail to try things on by hand. It has its own ID and settings, and no way to reach Gmail
    bundle "$B/play/Letterbox Test.app" -D DEMO Sources/MailApp/*.swift Tests/Support/*.swift Tests/App/*.swift; i="$B/play/Letterbox Test.app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string io.github.bwgibb.letterbox.play "$i"; plutil -replace CFBundleName -string "Letterbox Test" "$i"; plutil -remove CFBundleURLTypes "$i"; rm -f "$B/play/Letterbox Test.app/Contents/Resources/config.json"; codesign --force --sign - "$B/play/Letterbox Test.app"
    pkill -f "$app/Contents/MacOS/letterbox" && sleep 1 || true; mkdir -p "$HOME/Applications"; rm -rf "$app"; ditto "$B/play/Letterbox Test.app" "$app"; rm -rf "$B/play"; open "$app" ;;
  build|install)
    core; bundle "$B/Letterbox.app" Sources/MailApp/*.swift
    python3 scripts/sign-app.py "$B/Letterbox.app"; codesign --verify --strict "$B/Letterbox.app"
    if [[ "$1" = install ]]; then
      mkdir -p "$HOME/Applications"; rm -rf "$B/previous.app"
      [[ -e "$HOME/Applications/Letterbox.app" ]] && mv "$HOME/Applications/Letterbox.app" "$B/previous.app"
      ditto "$B/Letterbox.app" "$HOME/Applications/Letterbox.app"; codesign --verify --strict "$HOME/Applications/Letterbox.app"
      # letterbox:// links must open the installed app, never an old or unsigned copy.
      ls=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
      "$ls" -u "$B/previous.app" "$B/Letterbox.app" >/dev/null 2>&1 || true; "$ls" -f "$HOME/Applications/Letterbox.app"
      mkdir -p "$HOME/.local/bin"; install -m 755 scripts/letterbox "$HOME/.local/bin/letterbox"   # the command line for agents
    fi ;;
  *) echo "Usage: $0 [unit|check|demo|play|build|install]" >&2; exit 2 ;;
esac
