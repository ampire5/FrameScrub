#!/usr/bin/env bash
# Run the timeline bench or explicit app arguments with a disposable UserDefaults domain.
set -euo pipefail

if [[ $# -lt 1 || ! -x "$1" ]]; then
    echo "Usage: $0 PATH_TO_FRAMESCRUB [--seeded] [timeline options | -- app arguments]" >&2
    exit 2
fi
bin_dir=$(cd "$(dirname "$1")" && pwd -P)
binary="$bin_dir/$(basename "$1")"
shift

domain="local.framescrub.timeline-bench.$(/usr/bin/uuidgen)"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/framescrub-timeline.XXXXXXXX")
cleanup() {
    /usr/bin/defaults delete "$domain" >/dev/null 2>&1 || true
    rm -rf "$scratch"
    # cfprefsd can leave an empty plist after deleting the domain.
    rm -f "$HOME/Library/Preferences/$domain.plist"
}
trap cleanup EXIT

contents="$scratch/TimelineBench.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$binary" "$contents/MacOS/FrameScrub"
if [[ -d "$bin_dir/FrameScrub_FrameScrubCore.bundle" ]]; then
    cp -R "$bin_dir/FrameScrub_FrameScrubCore.bundle" "$contents/Resources/"
fi
cat > "$contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$domain</string>
    <key>CFBundleExecutable</key><string>FrameScrub</string>
    <key>CFBundleName</key><string>FrameScrub Timeline Bench</string>
    <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
EOF

if [[ ${1:-} == --seeded ]]; then
    shift
    /usr/bin/defaults write "$domain" timeline-film-height -int 72
    /usr/bin/defaults write "$domain" timeline-controls-always -bool true
    /usr/bin/defaults write "$domain" timeline-film-pinned -bool true
    /usr/bin/defaults write "$domain" timeline-film-mode -int 1
    /usr/bin/defaults write "$domain" timeline-lens-focus -float 0.6
    /usr/bin/defaults write "$domain" timeline-lens-density -float 5.0
fi

if [[ ${1:-} == -- ]]; then
    shift
    if [[ $# -eq 0 ]]; then
        echo "Expected app arguments after --" >&2
        exit 2
    fi
else
    set -- --bench-timeline "$@"
fi
"$contents/MacOS/FrameScrub" "$@"
