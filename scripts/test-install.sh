#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Boltun.app
test -x "$app/Contents/MacOS/Boltun"
root=$(mktemp -d "${TMPDIR:-/tmp}/boltun-install.XXXXXXXX")
trap 'rm -r "$root"' EXIT
swiftc Tools/install.swift -o "$root/install"
mkdir "$root/Applications" "$root/unrelated" "$root/links"
target="$root/Applications/Boltun.app"
"$root/install" "$app" "$root/Applications"
codesign --verify --strict --deep "$target"
iconutil -c iconset "$target/Contents/Resources/AppIcon.icns" -o "$root/AppIcon.iconset"
for size in 16 32 128 256 512; do
  test -s "$root/AppIcon.iconset/icon_${size}x${size}.png"
  test -s "$root/AppIcon.iconset/icon_${size}x${size}@2x.png"
done
before=$(stat -f %i "$target")
"$root/install" "$app" "$root/Applications"
test "$(stat -f %i "$target")" != "$before"
codesign --verify --strict --deep "$target"
ditto "$app" "$root/Boltun.app"
echo damaged >> "$root/Boltun.app/Contents/Resources/AppIcon.icns"
if "$root/install" "$root/Boltun.app" "$root/Applications"; then exit 1; fi
codesign --verify --strict --deep "$target"
mkdir -p "$root/sandbox/scripts"
cp scripts/build-app.sh "$root/sandbox/scripts/"
ln -s "$root/Applications" "$root/sandbox/build"
if "$root/sandbox/scripts/build-app.sh" 2>"$root/check.log"; then exit 1; fi
grep -q 'build must not be a symbolic link' "$root/check.log"
mkdir "$root/unrelated/Boltun.app"
touch "$root/unrelated/Boltun.app/keep"
if "$root/install" "$app" "$root/unrelated"; then exit 1; fi
test -f "$root/unrelated/Boltun.app/keep"
ln -s "$target" "$root/links/Boltun.app"
if "$root/install" "$app" "$root/links"; then exit 1; fi
test -L "$root/links/Boltun.app"
if "$root/install" "$root/unrelated/Boltun.app" "$root/Applications"; then exit 1; fi
codesign --verify --strict --deep "$target"
test -z "$(find "$root" -name '.boltun-install-*' -print -quit)"
echo 'Installer tests passed.'
