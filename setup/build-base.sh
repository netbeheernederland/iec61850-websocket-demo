#!/usr/bin/env bash
# Bake a golden image: Ubuntu cloud image (or, for a Pi, Raspberry Pi OS Lite,
# or Ubuntu's Pi image with --os ubuntu) + docker, avahi/nss-mdns, Kea
# (DHCPv4 + DDNS) and BIND preinstalled, so per-node cloud-init never has to
# touch apt (fast, deterministic, works even if the VM has no outbound DNS at
# boot). Kea and BIND stay disabled; only the edge's cloud-init enables them.
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
load_config
parse_image_target "$@"
need qemu-img

# Raspberry Pi images are ARM64. On an ARM64 host virt-customize runs Ubuntu's
# natively; elsewhere we chroot into the image through qemu-user emulation.
# Raspberry Pi OS always takes the chroot: its root partition is too full to
# install anything before it is grown, which only the chroot path does.
CUSTOMIZE=virt-customize
if [[ "$IMAGE_TARGET" != vm ]]; then
  need xz
  case "$(uname -m)" in
    aarch64|arm64) EMULATE=0 ;;
    *) EMULATE=1; CUSTOMIZE=chroot ;;
  esac
  [[ "$IMAGE_TARGET" != raspios ]] || CUSTOMIZE=chroot
  [[ -f "$IMAGE_SUMS" ]] || die "run ./download-images.sh ${IMAGE_ARGS} first"
fi
resolve_image_name "$IMAGE_SUMS"

if [[ "$CUSTOMIZE" == chroot ]]; then
  need sudo; need losetup; need parted; need e2fsck; need resize2fs; need chroot
  # The F (fix-binary) flag lets the kernel use the host's emulator from
  # inside the chroot without copying it into the image.
  binfmt=/proc/sys/fs/binfmt_misc/qemu-aarch64
  [[ "$EMULATE" == 0 ]] || { [[ -r "$binfmt" ]] && grep -qx enabled "$binfmt" && grep -q '^flags:.*F' "$binfmt"; } \
    || die "ARM64 emulation not registered. On Ubuntu run: sudo apt install qemu-user-static ; then rerun this script (see README.md)."
else
  need virt-customize
fi

# flash-kernel copies a new kernel/initrd to /boot/firmware, but skips itself
# in a chroot (which includes virt-customize) and can't detect a Pi model
# here, so it is rerun explicitly once the upgrade is done. All models share
# the same "pi" method; the name only has to match its database.
case "$IMAGE_TARGET" in
  rpi3) FK_MACHINE="Raspberry Pi 3 Model B Plus" ;;
  rpi4) FK_MACHINE="Raspberry Pi 4 Model B" ;;
  rpi5) FK_MACHINE="Raspberry Pi 5 Model B" ;;
  *)    FK_MACHINE= ;;
esac
FLASH_KERNEL_CMD="FK_FORCE=yes FK_IGNORE_EFI=yes FK_MACHINE='${FK_MACHINE}' flash-kernel"

# Fleet DHCP/DNS services, installed everywhere and enabled on the edge only.
EDGE_PACKAGES="kea-dhcp4-server kea-dhcp-ddns-server bind9 bind9-dnsutils"
EDGE_SERVICES="kea-dhcp4-server kea-dhcp-ddns-server named"

# Extra packages for Pi images only. I2C is already on in the stock config.txt
# (dtparam=i2c_arm=on); i2c-tools adds i2cdetect/i2cget/i2cset.
RPI_PACKAGES="i2c-tools"

# Same steps as the virt-customize call below, run as a script inside the
# chroot. Keep the two in sync.
RPI_GUEST_SCRIPT="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade
apt-get -y install docker.io docker-compose-v2 avahi-daemon libnss-mdns qemu-guest-agent ${EDGE_PACKAGES} ${RPI_PACKAGES}
apt-get clean
systemctl enable docker qemu-guest-agent avahi-daemon rti-issue.timer
systemctl disable ${EDGE_SERVICES}
sed -ri 's/^hosts:.*/hosts: files mdns4_minimal [NOTFOUND=return] dns/' /etc/nsswitch.conf
${FLASH_KERNEL_CMD}
rm -f /etc/machine-id && touch /etc/machine-id
echo rti-base > /etc/hostname
"

# The same for Raspberry Pi OS Lite, with its differences:
# - Debian's packages: docker-cli and docker-compose (the "docker compose"
#   plugin) are separate, and there is no flash-kernel; the raspi-firmware
#   kernel hooks copy a new kernel and initramfs to /boot/firmware themselves.
# - SSH, I2C and SPI are off by default. Ubuntu's image has all three on, and
#   dr-panel needs I2C and SPI.
# - userconfig.service asks for a user name on the console and keeps the boot
#   waiting for it; cloud-init creates the user here.
# - machine-id must say "uninitialized", not be empty: only then does systemd
#   see a first boot, which makes new SSH host keys and grows the filesystem.
#   A first boot also applies the unit presets, whose default is to enable, so
#   the services to keep off are listed in a preset too.
# - The DSI touch display is natively portrait, so its console, and with it the
#   boot log, is turned to landscape: 90 degrees clockwise, which is 270 to
#   the kernel, as DRM counts counterclockwise. The kernel ignores rotate=
#   without a mode, and the mode must be the panel's own (RPI_DSI_MODE).
#   A Pi 5 has two display ports, DSI-1 and DSI-2; HDMI is not affected unless
#   it is used together with the DSI display.
RPI_DSI_MODE="${RPI_DSI_MODE:-1200x1920}"
[[ "$RPI_DSI_MODE" =~ ^[0-9]+x[0-9]+$ ]] || die "RPI_DSI_MODE must be <width>x<height>: ${RPI_DSI_MODE}"
RPI_DSI_CMDLINE="video=DSI-1:${RPI_DSI_MODE},rotate=270 video=DSI-2:${RPI_DSI_MODE},rotate=270"
RASPIOS_GUEST_SCRIPT="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade
apt-get -y install docker.io docker-cli docker-compose avahi-daemon libnss-mdns ${EDGE_PACKAGES} ${RPI_PACKAGES}
apt-get clean
docker compose version
mkdir -p /etc/systemd/system-preset
printf 'disable %s.service\n' userconfig ${EDGE_SERVICES} > /etc/systemd/system-preset/10-rti.preset
systemctl enable docker ssh avahi-daemon rti-issue.timer
systemctl disable userconfig ${EDGE_SERVICES}
sed -ri 's/^#(dtparam=(i2c_arm|spi)=on)\$/\1/' /boot/firmware/config.txt
grep -qx dtparam=i2c_arm=on /boot/firmware/config.txt
grep -qx dtparam=spi=on /boot/firmware/config.txt
sed -i '1s/\$/ ${RPI_DSI_CMDLINE}/' /boot/firmware/cmdline.txt
grep -q '${RPI_DSI_CMDLINE}\$' /boot/firmware/cmdline.txt
echo i2c-dev > /etc/modules-load.d/i2c-dev.conf
rm -f /etc/ssh/ssh_host_*_key*
echo uninitialized > /etc/machine-id
echo rti-base > /etc/hostname
"

# Headroom for the upgrade and docker; the root partition only has ~1 GB
# free (Raspberry Pi OS: ~300 MB). It still grows to fill the SD card or SSD
# on first boot.
RPI_IMAGE_GROW="${RPI_IMAGE_GROW:-2G}"

RPI_MNT=
RPI_LOOP=
rpi_chroot_cleanup() {
  if [[ -n "$RPI_MNT" ]]; then
    sudo rm -f "${RPI_MNT}/usr/sbin/policy-rc.d" || true
    sudo umount -R "$RPI_MNT" 2>/dev/null || sudo umount -lR "$RPI_MNT" 2>/dev/null || true
    rmdir "$RPI_MNT" 2>/dev/null || true
    RPI_MNT=
  fi
  if [[ -n "$RPI_LOOP" ]]; then
    sudo losetup -d "$RPI_LOOP" || true
    RPI_LOOP=
  fi
}

# Loop-mount the raw Pi image and run its guest script in a chroot; on a
# non-ARM64 host the kernel's binfmt_misc hands ARM64 binaries to qemu-user.
customize_rpi_chroot() {
  local img="$1" guest_script="$RPI_GUEST_SCRIPT"
  [[ "$IMAGE_TARGET" != raspios ]] || guest_script="$RASPIOS_GUEST_SCRIPT"
  log "growing ${img} by ${RPI_IMAGE_GROW}"
  truncate -s "+${RPI_IMAGE_GROW}" "$img"
  parted -s "$img" resizepart 2 100%

  log "sudo is needed to loop-mount the image and chroot into it"
  # sudo -v asks for a password even where NOPASSWD would not, so try first.
  sudo -n true 2>/dev/null || sudo -v || die "sudo is required to build this Raspberry Pi image"
  trap rpi_chroot_cleanup EXIT
  RPI_LOOP="$(sudo losetup -Pf --show "$img")"
  sudo e2fsck -pf "${RPI_LOOP}p2" || (( $? == 1 ))  # 1 = fixed, still fine
  sudo resize2fs "${RPI_LOOP}p2"

  RPI_MNT="$(mktemp -d)"
  sudo mount "${RPI_LOOP}p2" "$RPI_MNT"
  sudo mkdir -p "${RPI_MNT}/boot/firmware"
  sudo mount "${RPI_LOOP}p1" "${RPI_MNT}/boot/firmware"
  local d
  for d in dev dev/pts proc sys; do sudo mount --bind "/${d}" "${RPI_MNT}/${d}"; done
  # Give the chroot the host's resolver. Ubuntu's /etc/resolv.conf links into
  # /run; Raspberry Pi OS has a plain file, covered for the build only.
  sudo mount -t tmpfs tmpfs "${RPI_MNT}/run"
  sudo mkdir -p "${RPI_MNT}/run/systemd/resolve"
  sudo cp -L /etc/resolv.conf "${RPI_MNT}/run/systemd/resolve/stub-resolv.conf"
  if [[ "$IMAGE_TARGET" == raspios ]]; then
    sudo mount --bind "${RPI_MNT}/run/systemd/resolve/stub-resolv.conf" "${RPI_MNT}/etc/resolv.conf"
  fi
  sudo install -m 0755 "${SETUP_DIR}/base/rti-issue" "${RPI_MNT}/usr/local/sbin/"
  sudo install -m 0644 "${SETUP_DIR}/base/rti-issue.service" "${SETUP_DIR}/base/rti-issue.timer" \
    "${RPI_MNT}/etc/systemd/system/"
  # Keep package postinst scripts from starting services inside the chroot.
  printf '#!/bin/sh\nexit 101\n' | sudo tee "${RPI_MNT}/usr/sbin/policy-rc.d" >/dev/null
  sudo chmod 0755 "${RPI_MNT}/usr/sbin/policy-rc.d"

  if [[ "$EMULATE" == 1 ]]; then
    log "installing packages under ARM64 emulation (needs network; expect 20+ minutes)"
  else
    log "installing packages (needs network; takes a few minutes)"
  fi
  sudo chroot "$RPI_MNT" /usr/bin/env -i \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/root LANG=C.UTF-8 \
    /bin/bash -euo pipefail -c "$guest_script"

  rpi_chroot_cleanup
  trap - EXIT
}

src="${IMAGES_DIR}/${SOURCE_IMAGE}"
out="$IMAGE_BASE_OUTPUT"
[[ -f "$src" ]] || die "run ./download-images.sh${IMAGE_ARGS:+ ${IMAGE_ARGS}} first (${src} missing)"

# Ubuntu may install host kernels readable only by root. Supermin needs one
# to boot its appliance; catch this before replacing the existing base image.
if [[ "$CUSTOMIZE" == chroot ]]; then
  :  # no appliance
elif [[ -n "${SUPERMIN_KERNEL:-}" ]]; then
  [[ -r "$SUPERMIN_KERNEL" ]] || die "SUPERMIN_KERNEL is not readable: ${SUPERMIN_KERNEL}"
else
  kernel_found=0
  kernel_readable=0
  for kernel in /lib/modules/*/vmlinuz /boot/vmlinuz-*; do
    [[ -f "$kernel" ]] || continue
    kernel_found=1
    if [[ -r "$kernel" ]]; then kernel_readable=1; fi
  done
  if [[ "$kernel_found" == 1 && "$kernel_readable" == 0 ]]; then
    die "libguestfs cannot read the host kernel. On Ubuntu run: sudo chmod 0644 /boot/vmlinuz* ; then rerun this script (see README.md)."
  fi
fi

log "creating standalone working copy for ${IMAGE_TARGET}"
rm -f "$out"
if [[ "$IMAGE_FORMAT" == raw ]]; then
  xz -dc "$src" > "$out"
else
  qemu-img convert -O qcow2 "$src" "$out"
fi

image_ready() {
  log "golden image ready: ${out}"
  if [[ "$IMAGE_TARGET" != vm ]]; then
    # The stock Pi user-data has no usable SSH login; pi-user-data.sh makes a
    # per-Pi copy of this base with one.
    warn "no SSH login yet: run ./pi-user-data.sh ${IMAGE_ARGS} --hostname <name> and flash images/<name>.img"
  fi
}

if [[ "$CUSTOMIZE" == chroot ]]; then
  customize_rpi_chroot "$out"
  image_ready
  exit 0
fi

log "installing packages into the image (needs network; takes a few minutes)"
virt-customize --network -a "$out" \
  --update \
  --install "docker.io,docker-compose-v2,avahi-daemon,libnss-mdns,qemu-guest-agent,${EDGE_PACKAGES// /,}" \
  ${FK_MACHINE:+--install "${RPI_PACKAGES// /,}"} \
  --upload "${SETUP_DIR}/base/rti-issue:/usr/local/sbin/rti-issue" \
  --chmod 0755:/usr/local/sbin/rti-issue \
  --upload "${SETUP_DIR}/base/rti-issue.service:/etc/systemd/system/rti-issue.service" \
  --upload "${SETUP_DIR}/base/rti-issue.timer:/etc/systemd/system/rti-issue.timer" \
  --run-command 'systemctl enable docker qemu-guest-agent avahi-daemon rti-issue.timer' \
  --run-command "systemctl disable ${EDGE_SERVICES}" \
  --run-command 'sed -ri "s/^hosts:.*/hosts: files mdns4_minimal [NOTFOUND=return] dns/" /etc/nsswitch.conf' \
  ${FK_MACHINE:+--run-command "$FLASH_KERNEL_CMD"} \
  --run-command 'rm -f /etc/machine-id && touch /etc/machine-id' \
  --run-command 'echo rti-base > /etc/hostname'

image_ready
