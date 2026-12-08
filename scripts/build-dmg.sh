#!/bin/bash
# Release arm64 bundle and verified, drag-to-install disk image.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: bash scripts/build-dmg.sh [--swiftpm] [--app-path <Lynx.app>]
                               [--no-finder-layout] [--output-dir <dir>]
DEVELOPER_DIR selects Xcode; CODESIGN_IDENTITY defaults to '-' (ad-hoc).
USAGE
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
force_swiftpm=false
finder_layout=true
app_path=''
output_dir=''
while (($#)); do
  case "$1" in
    --swiftpm) force_swiftpm=true; shift ;;
    --no-finder-layout) finder_layout=false; shift ;;
    --app-path|--output-dir)
      (($# >= 2)) && [[ -n "$2" && "$2" != --* ]] || { usage >&2; exit 2; }
      if [[ "$1" == --app-path ]]; then app_path="$2"; else output_dir="$2"; fi
      shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
[[ "$(uname -s)" == Darwin ]] || fail 'DMG packaging requires macOS.'
# Resolve caller-supplied paths before changing to the repository root.
if [[ -n "$app_path" ]]; then
  [[ -d "$app_path" ]] || fail "Application not found: $app_path"
  app_path="$(cd -P -- "$app_path" && pwd -P)"
fi
if [[ -n "$output_dir" && "$output_dir" != /* ]]; then output_dir="$PWD/$output_dir"; fi
cd "$(dirname "$0")/.."
repo_root="$(pwd -P)"
output_dir="${output_dir:-$repo_root/build}"
# Both allocation roots must stay outside a supplied bundle. Find the nearest
# existing ancestor without creating anything, then follow its physical parents.
# File identity handles symlinks and filesystem case rules without folding names.
check_outside_input_app() {
  local probe="$1" option="$2"
  [[ "/$probe/" != *"/../"* ]] || fail "$option must not contain .. path components."
  while [[ ! -d "$probe" ]]; do
    [[ "$probe" != / ]] || fail "Cannot resolve $option directory."
    probe="$(dirname "$probe")"
  done
  probe="$(cd -P -- "$probe" && pwd -P)"
  while :; do
    [[ ! "$probe" -ef "$app_path" ]] || fail "$option must be outside --app-path."
    [[ "$probe" != / ]] || break
    probe="$(dirname "$probe")"
  done
}
temp_base="${TMPDIR:-/tmp}"
if [[ "$temp_base" != /* ]]; then temp_base="$PWD/$temp_base"; fi
if [[ -n "$app_path" ]]; then
  check_outside_input_app "$output_dir" '--output-dir'
  check_outside_input_app "$temp_base" 'TMPDIR'
fi
sign_identity="${CODESIGN_IDENTITY:--}"
work_dir=''
mount_dir=''
rw_mount=''
verify_mount=''
layout_pid=''
cleanup() {
  local result=$?
  trap - EXIT
  if [[ -n "$layout_pid" ]]; then kill "$layout_pid" 2>/dev/null || true; wait "$layout_pid" 2>/dev/null || true; fi
  local mount_path
  for mount_path in "$verify_mount" "$rw_mount"; do
    [[ -n "$mount_path" ]] || continue
    if mount | /usr/bin/grep -Fq " on $mount_path ("; then
      hdiutil detach -quiet "$mount_path" || hdiutil detach -quiet -force "$mount_path" || {
        warn "Could not detach $mount_path; leaving scratch directory for recovery."
        exit 1
      }
    fi
  done
  if [[ -n "$mount_dir" ]]; then rm -rf "$mount_dir"; fi
  if [[ -n "$work_dir" ]]; then rm -rf "$work_dir"; fi
  exit "$result"
}
# Install cleanup before either allocation: failure of the second mktemp must
# still remove the first directory.
trap cleanup EXIT
mkdir -p "$output_dir"
work_dir="$(mktemp -d "$output_dir/.lynx-dmg.XXXXXX")"
# macOS rejects mountpoints on some external filesystems. Mount only in the
# local OS scratch directory; deliverable files remain in output_dir.
mount_dir="$(mktemp -d "$temp_base/lynx-dmg-mounts.XXXXXX")"
mount_dir="$(cd "$mount_dir" && pwd -P)"
rw_mount="$mount_dir/read-write"
verify_mount="$mount_dir/verify"

# A successful version probe, rather than an existing directory, establishes
# that a complete Xcode is available. A selected Xcode build may never fall back.
xcode_dir=''
if [[ -z "$app_path" && "$force_swiftpm" == false ]]; then
  if [[ -n "${DEVELOPER_DIR:-}" ]] && xcodebuild -version >/dev/null 2>&1; then
    xcode_dir="$DEVELOPER_DIR"
  elif env -u DEVELOPER_DIR xcodebuild -version >/dev/null 2>&1; then
    xcode_dir="$(env -u DEVELOPER_DIR xcode-select -p)"
  else
    for candidate in /Applications/Xcode*.app/Contents/Developer /Volumes/*/Applications/Xcode*.app/Contents/Developer /Volumes/*/Xcode*.app/Contents/Developer; do
      [[ -d "$candidate" ]] || continue
      if DEVELOPER_DIR="$candidate" xcodebuild -version >/dev/null 2>&1; then xcode_dir="$candidate"; break; fi
    done
  fi
fi
if [[ -z "$app_path" ]]; then
  if [[ -n "$xcode_dir" ]]; then
    printf 'Building Release with Xcode: %s\n' "$xcode_dir"
    DEVELOPER_DIR="$xcode_dir" xcodebuild -project Lynx.xcodeproj -scheme Lynx \
      -configuration Release -derivedDataPath "$work_dir/Xcode" \
      -destination 'platform=macOS,arch=arm64' ARCHS=arm64 \
      CODE_SIGN_IDENTITY="$sign_identity" build
    app_path="$work_dir/Xcode/Build/Products/Release/Lynx.app"
  else
    printf '%s\n' 'Building SwiftPM Release arm64 (without actool; using bundled icns and brand PNGs).'
    # Ignore an invalid developer override; a valid override remains useful for SwiftPM.
    if [[ -n "${DEVELOPER_DIR:-}" ]] && ! xcrun --find swift >/dev/null 2>&1; then unset DEVELOPER_DIR; fi
    swift build -c release --build-system native --product Lynx --arch arm64
    binary_dir="$(swift build -c release --build-system native --arch arm64 --show-bin-path)"
    app_path="$work_dir/Release/Lynx.app"
    mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
    ditto "$binary_dir/Lynx" "$app_path/Contents/MacOS/Lynx"
    ditto macOS/Info.plist "$app_path/Contents/Info.plist"
    for resource in LICENSE ThirdPartyNotices.md macOS/Lynx.icns; do
      ditto "$resource" "$app_path/Contents/Resources/$(basename "$resource")"
    done
    for appearance in Light Dark; do
      ditto "macOS/Assets.xcassets/BrandMark$appearance.imageset/mark.png" "$app_path/Contents/Resources/BrandMark$appearance.png"
    done
  fi
fi
[[ -f "$app_path/Contents/MacOS/Lynx" ]] || fail 'Missing Lynx executable.'
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "Invalid application version: $version"
stage_dir="$work_dir/stage"
mkdir -p "$stage_dir" "$rw_mount" "$verify_mount"
# Sign our copy, so --app-path never mutates the caller's bundle.
ditto "$app_path" "$stage_dir/Lynx.app"
codesign --force --deep --options runtime --sign "$sign_identity" "$stage_dir/Lynx.app"
verify_app() {
  codesign --verify --deep --strict "$1"
  [[ "$(lipo -archs "$1/Contents/MacOS/Lynx")" == arm64 ]] || fail 'Expected an arm64-only Lynx executable.'
  [[ -f "$1/Contents/Resources/Lynx.icns" ]] || fail 'Missing app icon.'
  [[ -f "$1/Contents/Resources/LICENSE" && -f "$1/Contents/Resources/ThirdPartyNotices.md" ]] || fail 'Missing license notices.'
  local unexpected_files
  unexpected_files="$(find "$1/Contents" \( -name '*.md' ! -name 'ThirdPartyNotices.md' -o -name 'docs' -o -name '.git' -o -name '*.xcodeproj' \) -print)"
  [[ -z "$unexpected_files" ]] || fail "Unexpected development/documentation files inside Lynx.app: $unexpected_files"
}
verify_app "$stage_dir/Lynx.app"
ln -s /Applications "$stage_dir/Applications"
dmg_bg_src="$repo_root/macOS/dmg-background.tiff"
has_dmg_bg=false
if [[ -f "$dmg_bg_src" ]]; then
  mkdir -p "$stage_dir/.background"
  ditto "$dmg_bg_src" "$stage_dir/.background/dmg-background.tiff"
  has_dmg_bg=true
fi
if [[ -f "$repo_root/macOS/Lynx.icns" ]]; then
  ditto "$repo_root/macOS/Lynx.icns" "$stage_dir/.VolumeIcon.icns"
fi
# Leave ample room for Finder's metadata on the writable image.
stage_kb="$(du -sk "$stage_dir" | awk '{print $1}')"
size_mb=$(( (stage_kb + 1023) / 1024 + 32 ))
hdiutil create -quiet -size "${size_mb}m" -fs HFS+ -volname Lynx \
  -srcfolder "$stage_dir" -format UDRW "$work_dir/writable.dmg"
if [[ "$finder_layout" == true ]]; then
  rw_mount="$(hdiutil attach -readwrite -noverify -noautoopen "$work_dir/writable.dmg" | awk -F'\t' '$NF ~ /^\/Volumes\// { print $NF; exit }')"
  [[ -n "$rw_mount" && -d "$rw_mount" ]] || fail 'Failed to mount writable DMG for Finder layout.'
else
  hdiutil attach -nobrowse -mountpoint "$rw_mount" "$work_dir/writable.dmg"
fi
if [[ -f "$rw_mount/.VolumeIcon.icns" ]]; then
  chflags hidden "$rw_mount/.VolumeIcon.icns" 2>/dev/null || true
  if [[ -x /usr/bin/SetFile ]]; then
    /usr/bin/SetFile -a C "$rw_mount" 2>/dev/null || true
  fi
fi
if [[ -d "$rw_mount/.background" ]]; then
  chflags hidden "$rw_mount/.background" 2>/dev/null || true
  if [[ -x /usr/bin/SetFile ]]; then
    /usr/bin/SetFile -a V "$rw_mount/.background" 2>/dev/null || true
  fi
fi
if [[ "$finder_layout" == true ]]; then
  console_user="$(stat -f '%Su' /dev/console)"
  if [[ "$console_user" == root || "$console_user" == loginwindow ]] || ! pgrep -x Finder >/dev/null; then
    warn 'Finder layout skipped (no active Finder session).'
  else
    bg_arg=''
    if [[ "$has_dmg_bg" == true && -f "$rw_mount/.background/dmg-background.tiff" ]]; then
      bg_arg="$rw_mount/.background/dmg-background.tiff"
    fi
    # Both the Apple event and its process have bounded lifetimes. Rejected
    # Automation permission or a headless session must not prevent packaging.
    osascript - "$rw_mount" "$bg_arg" >"$work_dir/finder.log" 2>&1 <<'APPLESCRIPT' &
on run argv
  with timeout of 20 seconds
    set mountPath to item 1 of argv
    set bgPath to item 2 of argv
    tell application "Finder"
      set diskFolder to POSIX file mountPath as alias
      open diskFolder
      delay 0.5
      set diskWindow to container window of diskFolder
      set current view of diskWindow to icon view
      set toolbar visible of diskWindow to false
      set statusbar visible of diskWindow to false
      set sidebar width of diskWindow to 0
      set bounds of diskWindow to {200, 140, 840, 558}
      set viewOptions to icon view options of diskWindow
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 112
      set text size of viewOptions to 13
      if bgPath is not "" then
        set background picture of viewOptions to (POSIX file bgPath as alias)
      end if
      set position of item "Lynx.app" of diskFolder to {180, 212}
      set position of item "Applications" of diskFolder to {460, 212}
      update diskFolder without registering applications
      delay 1.0
      close diskWindow
    end tell
  end timeout
end run
APPLESCRIPT
    layout_pid=$!
    for ((attempt=0; attempt<25; attempt++)); do
      kill -0 "$layout_pid" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "$layout_pid" 2>/dev/null; then
      kill "$layout_pid" 2>/dev/null || true
      warn 'Finder layout skipped (25-second timeout).'
    fi
    if ! wait "$layout_pid"; then
      warn 'Finder layout skipped (headless or Automation permission denied).'
      cat "$work_dir/finder.log" >&2
    fi
    layout_pid=''
    sync
    sleep 0.5
  fi
fi
hdiutil detach -quiet "$rw_mount"
final_name="Lynx-$version-arm64.dmg"
# Convert and validate in scratch space before replacing a previous output.
hdiutil convert -quiet "$work_dir/writable.dmg" -format UDZO \
  -imagekey zlib-level=9 -o "$work_dir/$final_name"
hdiutil verify "$work_dir/$final_name"
hdiutil attach -readonly -nobrowse -mountpoint "$verify_mount" "$work_dir/$final_name"
verify_app "$verify_mount/Lynx.app"
[[ -L "$verify_mount/Applications" && "$(readlink "$verify_mount/Applications")" == /Applications ]] || fail 'Invalid /Applications link.'
hdiutil detach -quiet "$verify_mount"
(cd "$work_dir" && shasum -a 256 "$final_name" >"$final_name.sha256" && shasum -a 256 -c "$final_name.sha256")
mv -f "$work_dir/$final_name" "$output_dir/$final_name"
mv -f "$work_dir/$final_name.sha256" "$output_dir/$final_name.sha256"
(cd "$output_dir" && shasum -a 256 -c "$final_name.sha256")
printf 'Verified DMG: %s\n' "$output_dir/$final_name"
ls -lh "$output_dir/$final_name" "$output_dir/$final_name.sha256"
