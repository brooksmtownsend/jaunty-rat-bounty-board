#!/usr/bin/env bash
# Builds dist/JauntyRatBountyBoard-<version>.zip, ready to upload to CurseForge
# or share in Discord. The version comes from the .toc's "## Version:" line.
#
# Usage:  ./package.sh            build the zip
#         ./package.sh 1.4.0      set the .toc version to 1.4.0 first, then build
set -euo pipefail

cd "$(dirname "$0")"
ADDON="JauntyRatBountyBoard"
TOC="$ADDON/$ADDON.toc"

[ -f "$TOC" ] || { echo "error: $TOC not found" >&2; exit 1; }

if [ $# -ge 1 ]; then
    sed -i.bak "s/^## Version:.*/## Version: $1/" "$TOC" && rm -f "$TOC.bak"
fi

VERSION=$(sed -n 's/^## Version:[[:space:]]*//p' "$TOC" | tr -d '\r')
[ -n "$VERSION" ] || { echo "error: no '## Version:' line in $TOC" >&2; exit 1; }

# Every file the .toc loads must exist, and so must the logo texture.
missing=0
while IFS= read -r line; do
    line=${line%$'\r'}
    case "$line" in ""|"#"*) continue ;; esac
    [ -f "$ADDON/$line" ] || { echo "error: $TOC lists $line but it's missing" >&2; missing=1; }
done < "$TOC"
[ -f "$ADDON/logo.tga" ] || { echo "error: $ADDON/logo.tga is missing" >&2; missing=1; }
[ "$missing" -eq 0 ] || exit 1

mkdir -p dist
OUT="dist/$ADDON-$VERSION.zip"
rm -f "$OUT"

# Only the addon folder goes in the zip; skip hidden files and editor junk.
zip -qr "$OUT" "$ADDON" -x '*/.*' -x '*/.*/*' -x '*~' -x '*.bak'

echo "Built $OUT"
unzip -l "$OUT" | tail -n +4 | sed '$d' | sed '$d'
