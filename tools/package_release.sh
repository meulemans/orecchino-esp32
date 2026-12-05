#!/bin/bash
# Assemble release assets from a tagged checkout and the downloaded build artifacts.
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "Usage: $0 TAG REVISION ARTIFACTS_DIR OUTPUT_DIR" >&2
  exit 1
fi

tag="$1"
revision="$2"
artifacts="$(realpath "$3")"
output="$(realpath -m "$4")"
if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]] ||
   [ "$(git rev-parse HEAD)" != "$revision" ]; then
  echo "Expected a vMAJOR.MINOR.PATCH tag and the checked-out commit SHA." >&2
  exit 1
fi

prefix="Orecchino-$tag"
windows="$artifacts/release-windows/Orecchino.exe"
mac="$artifacts/release-macos/macOS-universal.zip"
boards=(xiao-esp32-c3 sensecap-indicator lilygo-t5epd lilygo-t-embed-cc1101 waveshare-amoled test-beacon-xiao-esp32-c3)

require_file() {
  if [ ! -s "$1" ]; then
    echo "Missing release build file: $1" >&2
    exit 1
  fi
}

require_file "$windows"
require_file "$mac"
file -b "$windows" | grep -E '^PE32\+ executable.*\(GUI\).*x86-64'
unzip -Z -1 "$mac" Orecchino.app/Contents/MacOS/Orecchino >/dev/null
test "$(unzip -p "$mac" Orecchino.app/Contents/Resources/REVISION.txt)" = "$(printf 'Tag: %s\nCommit: %s' "$tag" "$revision")"
for board in "${boards[@]}"; do
  firmware="$artifacts/release-firmware-$board"
  require_file "$firmware/flash_args"
  require_file "$firmware/FIRMWARE.txt"
  require_file "$firmware/LICENSE"
  require_file "$firmware/THIRD_PARTY.md"
  mapfile -t binaries < <(awk 'NR > 1 {print $2}' "$firmware/flash_args")
  if [ "${#binaries[@]}" -ne 4 ]; then
    echo "Expected four flash files for $board." >&2
    exit 1
  fi
  for bin in "${binaries[@]}"; do
    [[ "$bin" =~ ^[0-9A-Za-z_.-]+\.bin$ ]]
    require_file "$firmware/$bin"
  done
done

# Use the commit tree so local secrets and build outputs cannot enter the source ZIP.
# Leave the previous tracked Windows download out of the new archive.
mkdir -- "$output"
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT
complete="$output/$prefix-complete-Windows-x64.zip"
git archive --format=zip --prefix="$prefix/" --output="$complete" "$revision" -- \
  . ':(exclude)Orecchino-volledig-project-Windows-x64.zip'

printf 'Tag: %s\nCommit: %s\n' "$tag" "$revision" > "$output/REVISION.txt"
mkdir -p "$staging/$prefix/app-windows" "$staging/windows"
cp "$output/REVISION.txt" "$staging/$prefix/"
cp "$windows" "$staging/$prefix/app-windows/"
(cd "$staging" && zip -q -X "$complete" "$prefix/REVISION.txt" "$prefix/app-windows/Orecchino.exe")

git archive "$revision" -- app-windows/README.md app-windows/LICENSE app-windows/licenties/ \
  ':(glob)app-windows/vendor/**/LICENSE*' ':(glob)app-windows/vendor/**/PATENTS' \
  'app-windows/ui/vendor/leaflet/LICENSE' 'app-windows/ui/vendor/leaflet/leaflet-src.js' \
  ':(glob)app-windows/ui/vendor/fonts/*-OFL.txt' \
  | tar -xf - -C "$staging/windows" --strip-components=1
cp "$windows" "$output/REVISION.txt" "$staging/windows/"
(cd "$staging/windows" && zip -q -X -r "$output/$prefix-Windows-x64.zip" .)

cp "$mac" "$output/$prefix-macOS-universal.zip"
for board in "${boards[@]}"; do
  (cd "$artifacts/release-firmware-$board" && zip -q -X "$output/$prefix-firmware-$board.zip" ./*)
done

cd "$output"
for archive in ./*.zip; do unzip -tq "$archive"; done
sha256sum -- *.zip REVISION.txt > SHA256SUMS.txt
