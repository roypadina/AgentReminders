#!/bin/bash
# Regenerates the Agent Reminders demo from scratch: compile the app's real code (AgentRemindersCore + the AgentReminders UI sources, as static
# modules) + kit + scene, render frames offscreen (no window is ever shown, nothing is clicked or captured, no keychain item or reminders file is
# read, the installed app is never launched), encode. One command: ./render.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="${KIT:-$HERE}"; [ -f "$KIT/DemoKit.swift" ] || KIT="$HERE/../kit"          # repo: kit is vendored next to this file
APP="${APP_SRC:-$HERE/../..}"                                                   # repo: docs/demo -> repo root
GIF="${GIF:-$HERE/../demo.gif}"                                                 # repo: docs/demo.gif
BUILD="${BUILD:-${TMPDIR:-/tmp}/agent-reminders-demo}"                          # never inside the repo (hundreds of MB of frames)
DEMO="$BUILD/Demo.app/Contents"
mkdir -p "$DEMO/MacOS" "$DEMO/Resources"
cp "$HERE/../../CHANGELOG.md" "$DEMO/Resources/"
PDS="${PDS:-$APP/.build/checkouts/PadinaDesignSystem}"                       # the design system SwiftPM fetched (`swift build` once first)
limit() { perl -e 'alarm shift; exec @ARGV' 600 "$@"; }                         # macOS has no `timeout`
# The app's logic lives in AgentRemindersCore; the UI sources `import AgentRemindersCore`. Both become static modules (UI with -enable-testing, so
# the scene can `@testable import` its internal views, Store and Fixtures). main.swift (the app's entry point) is left out.
limit swiftc -swift-version 5 -O -emit-library -static -module-name AgentRemindersCore -emit-module -emit-module-path "$BUILD/AgentRemindersCore.swiftmodule" \
  -suppress-warnings -o "$BUILD/libAgentRemindersCore.a" "$APP"/Sources/AgentRemindersCore/*.swift
limit "$PDS/Scripts/build-module.sh" "$BUILD/pds" arm64-apple-macos14
UI=()
for f in "$APP"/Sources/AgentReminders/*.swift; do [ "$(basename "$f")" = main.swift ] || UI+=("$f"); done
# Sparkle (Updates.swift): the binary framework SwiftPM fetched (`swift build` once first); never started by the demo.
SPARKLE="${SPARKLE:-$APP/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64}"
limit swiftc -swift-version 5 -O -parse-as-library -enable-testing -emit-library -static -module-name AgentReminders -emit-module \
  -emit-module-path "$BUILD/AgentReminders.swiftmodule" -I "$BUILD" -I "$BUILD/pds" -F "$SPARKLE" -suppress-warnings -o "$BUILD/libAgentReminders.a" "${UI[@]}"
limit swiftc -swift-version 5 -parse-as-library -O -suppress-warnings -I "$BUILD" -I "$BUILD/pds" -L "$BUILD" -L "$BUILD/pds" -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" \
  -lAgentReminders -lAgentRemindersCore -lPadinaDesignSystem -o "$DEMO/MacOS/demo" "$KIT/DemoKit.swift" "$HERE/scene.swift"
rm -rf "$BUILD/frames"
# The scene only uses memory stores (Fixtures, `ReminderStore(url: nil)`); AGENT_REMINDERS_STORE points anything else at a scratch file anyway.
AGENT_REMINDERS_ASSETS="$APP/Assets/icons" AGENT_REMINDERS_STORE="$BUILD/scratch-reminders.json" \
  limit "$DEMO/MacOS/demo" "$BUILD/frames" 30 -AppleLocale en_US -AppleLanguages "(en)"   # en_US: "9:00 AM"-style times
POSTER=${POSTER:-165}  # 5.5 s: the Capsule open under the pointer, before the click (shows the app, never the empty desktop)
limit "$KIT/encode.sh" "$BUILD/frames" "$GIF" "${MP4:-}" "${WEBP:-}" "${POSTER:-}"
rm -rf "$BUILD/frames"                                                            # only after a successful encode (set -e)
