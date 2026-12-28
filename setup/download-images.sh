#!/usr/bin/env bash
# Download + checksum-verify the base OS image: the Ubuntu cloud image for the
# demo VMs, or with --rpi a Raspberry Pi image (Raspberry Pi OS Lite, or Ubuntu
# with --os ubuntu). Idempotent: skips the download when the local copy already
# matches the published SHA256.
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
load_config
parse_image_target "$@"
need curl; need sha256sum

mkdir -p "$IMAGES_DIR"

log "fetching checksum manifest"
if [[ "$IMAGE_TARGET" == raspios ]]; then
  # Follow the "latest" redirect once, so image and checksum are one release.
  image_url="$(curl -fsSIL -o /dev/null -w '%{url_effective}' "$RASPIOS_URL")"
  sums_url="${image_url}.sha256"
else
  image_url=
  sums_url="${UBUNTU_BASE_URL}/SHA256SUMS"
fi
curl -fsSL -o "$IMAGE_SUMS" "$sums_url"
resolve_image_name "$IMAGE_SUMS"
image_url="${image_url:-${UBUNTU_BASE_URL}/${SOURCE_IMAGE}}"
img="${IMAGES_DIR}/${SOURCE_IMAGE}"
want="$(awk -v f="${SOURCE_IMAGE}" '{ name=$2; sub(/^\*/, "", name); if (name==f) print $1 }' "$IMAGE_SUMS")"
[[ -n "$want" ]] || die "no checksum for ${SOURCE_IMAGE} in manifest"

if [[ -f "$img" ]] && [[ "$(sha256sum "$img" | cut -d' ' -f1)" == "$want" ]]; then
  log "${SOURCE_IMAGE} already present and verified"
  exit 0
fi

log "downloading ${SOURCE_IMAGE}"
curl -fL --progress-bar -o "${img}.part" "$image_url"
got="$(sha256sum "${img}.part" | cut -d' ' -f1)"
[[ "$got" == "$want" ]] || die "checksum mismatch: got ${got} want ${want}"
mv "${img}.part" "$img"
log "saved ${img}"
