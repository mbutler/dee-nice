#!/bin/bash
# Copyright (C) 2026 Matthew Butler
#
# dee-nice is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Assemble dist/dee-nice.app. Finder shows one icon. mpv and ffmpeg for
# both Apple Silicon and Intel are inside. The running slice picks its folder.
#
# Players, fetched into .tools when missing:
#   .tools/mpv-macos-15-aarch64/mpv.app    mpv 0.41.0, macOS 15, arm64
#   .tools/mpv-macos-15-x86_64/mpv.app     mpv 0.41.0, macOS 15, Intel
# The macOS 27 player in .tools/mpv-macos is not copied. It will not start
# on Sequoia. mpv 0.42.0's macOS 15 arm build loads a library stamped 15.8.1,
# so this bundle stays on 0.41.0, whose libraries are stamped 15.0 or older.
#
# ffmpeg, conda-forge 9.0.2 with VideoToolbox. Not fetched by this script:
#   .tools/mpv                 osx-arm64 prefix
#   .tools/ffmpeg-x86_64       osx-64 prefix
#     CONDA_SUBDIR=osx-64 conda create -y -p .tools/ffmpeg-x86_64 \
#       --override-channels -c conda-forge "ffmpeg=9.0.2"
# The conda mpv binary is not copied. It cannot open a window.
#
# Every bundled Mach-O must load on macOS 15.7.3. That is the operator
# MacBook's version. A higher stamp will not start there.
#
# This bundle is a local proof. dee-nice is GPL-3.0-or-later. It is not notarized.
# The script also writes dist/dee-nice.dmg, the single file a person downloads.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
arm_mpv="$root/.tools/mpv-macos-15-aarch64"
intel_mpv="$root/.tools/mpv-macos-15-x86_64"
arm_prefix="$root/.tools/mpv"
intel_prefix="$root/.tools/ffmpeg-x86_64"
out="$root/dist/dee-nice.app"
macos="$out/Contents/MacOS"
resources="$out/Contents/Resources"
max_os="15.7.3"

fetch_mpv() {
  local dest="$1"
  local url="$2"
  if [[ -x "$dest/mpv.app/Contents/MacOS/mpv" ]]; then
    return
  fi
  local work
  work="$(mktemp -d)"
  curl -fsSL -o "$work/mpv.zip" "$url"
  unzip -q "$work/mpv.zip" -d "$work"
  tar -xzf "$work/mpv.tar.gz" -C "$work"
  rm -rf "$dest"
  mkdir -p "$dest"
  ditto "$work/mpv.app" "$dest/mpv.app"
  rm -rf "$work"
}

fetch_mpv "$arm_mpv" "https://github.com/mpv-player/mpv/releases/download/v0.41.0/mpv-v0.41.0-macos-15-arm.zip"
fetch_mpv "$intel_mpv" "https://github.com/mpv-player/mpv/releases/download/v0.41.0/mpv-v0.41.0-macos-15-intel.zip"

if [[ ! -x "$arm_prefix/bin/ffmpeg" || ! -x "$arm_prefix/bin/ffprobe" ]]; then
  echo "Need conda-forge ffmpeg and ffprobe at .tools/mpv/bin/" >&2
  exit 1
fi
if [[ ! -x "$intel_prefix/bin/ffmpeg" || ! -x "$intel_prefix/bin/ffprobe" ]]; then
  echo "Need conda-forge osx-64 ffmpeg and ffprobe at .tools/ffmpeg-x86_64/bin/" >&2
  exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=11.0
cargo build --release --locked -p dee-nice --target aarch64-apple-darwin
cargo build --release --locked -p dee-nice --target x86_64-apple-darwin

rm -rf "$out"
mkdir -p "$macos" "$resources"
lipo -create \
  -output "$macos/dee-nice" \
  "$root/target/aarch64-apple-darwin/release/dee-nice" \
  "$root/target/x86_64-apple-darwin/release/dee-nice"
cp "$root/LICENSE" "$resources/LICENSE"
cp "$root/THIRD-PARTY-NOTICES" "$resources/THIRD-PARTY-NOTICES"
cp "$root/apps/desktop/assets/AppIcon.icns" "$resources/AppIcon.icns"
chmod +x "$macos/dee-nice"

install_arch() {
  local arch="$1"
  local mpv_dir="$2"
  local prefix="$3"
  local dest="$macos/$arch"
  mkdir -p "$dest/bin" "$dest/lib"
  ditto "$mpv_dir/mpv.app" "$dest/mpv.app"
  cp "$prefix/bin/ffmpeg" "$prefix/bin/ffprobe" "$dest/bin/"
  chmod +x "$dest/bin/ffmpeg" "$dest/bin/ffprobe"
  python3 - "$dest/bin/ffmpeg" "$dest/bin/ffprobe" "$prefix/lib" "$dest/lib" <<'PY'
import os
import shutil
import subprocess
import sys

bins = sys.argv[1:3]
lib_root = sys.argv[3]
dest = sys.argv[4]
seen = set()
queue = list(bins)
while queue:
    path = queue.pop()
    if path in seen or not os.path.isfile(path):
        continue
    seen.add(path)
    output = subprocess.check_output(["otool", "-L", path], text=True)
    for line in output.splitlines()[1:]:
        dep = line.strip().split(" (", 1)[0]
        if not dep.startswith("@rpath/"):
            continue
        name = dep.split("/", 1)[1]
        candidate = os.path.join(lib_root, name)
        if os.path.isfile(candidate):
            queue.append(candidate)
        else:
            raise SystemExit(f"missing library {name} for {path}")
for path in seen:
    if path in bins:
        continue
    shutil.copy2(path, os.path.join(dest, os.path.basename(path)))
PY
}

install_arch aarch64 "$arm_mpv" "$arm_prefix"
install_arch x86_64 "$intel_mpv" "$intel_prefix"

python3 - "$out" "$max_os" <<'PY'
import os
import subprocess
import sys

root = sys.argv[1]
limit = tuple(int(part) for part in sys.argv[2].split("."))

def parse(version):
    nums = [int(part) for part in version.split(".")]
    while len(nums) < len(limit):
        nums.append(0)
    return tuple(nums[: len(limit)])

too_new = []
for dirpath, _, files in os.walk(root):
    for name in files:
        path = os.path.join(dirpath, name)
        if not os.path.isfile(path):
            continue
        result = subprocess.run(
            ["otool", "-l", path],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            continue
        minos = None
        in_version = False
        for line in result.stdout.splitlines():
            if "LC_BUILD_VERSION" in line:
                in_version = True
            elif in_version and "minos" in line:
                minos = line.split()[-1]
                break
        if minos and parse(minos) > limit:
            too_new.append(f"{minos} {path}")
if too_new:
    print("\n".join(too_new), file=sys.stderr)
    raise SystemExit(f"a bundled binary needs a newer macOS than {sys.argv[2]}")
PY

cat > "$out/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>dee-nice</string>
  <key>CFBundleExecutable</key>
  <string>dee-nice</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>app.dee-nice</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>dee-nice</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.1</string>
  <key>CFBundleVersion</key>
  <string>0.1.1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.video</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

xattr -cr "$out" || true
codesign --force --deep --sign - "$out"

# The Applications shortcut has to be created on the mounted image.
# Giving hdiutil a folder that already contains that symlink makes it
# follow the link and copy the Mac's Applications folder into the image.
dmg="$root/dist/dee-nice.dmg"
work="$(mktemp -d)"
sparse="$work/dee-nice.sparseimage"
mount="$work/mnt"
mkdir -p "$mount"
cleanup() {
  if mount | grep -F -q "on $mount "; then
    hdiutil detach "$mount" >/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
hdiutil create -size 8g -fs HFS+ -volname "dee-nice" -type SPARSE -ov "$sparse" >/dev/null
hdiutil attach -readwrite -noverify -noautoopen -mountpoint "$mount" "$sparse" >/dev/null
ditto "$out" "$mount/dee-nice.app"
ln -s /Applications "$mount/Applications"
sync
hdiutil detach "$mount" >/dev/null
rm -f "$dmg"
hdiutil convert "$sparse" -format UDZO -o "$dmg" >/dev/null

echo "Built $out"
echo "Built $dmg"
