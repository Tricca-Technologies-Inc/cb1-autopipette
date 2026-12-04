#!/usr/bin/env bash
# One-time bootstrap for a fresh CB1 (Armbian minimal, kernel >= 6.x image).
# Everything imperative lives HERE; after this script, system-manager owns
# the machine's config and `switch` is the only command you need.
#
# Run over ETHERNET or serial console — wifi handling is reconfigured below.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then echo "run as root: sudo bash bootstrap.sh" >&2; exit 1; fi

REPO_DIR=/opt/cb1-autopipette
LOGO="$REPO_DIR/config/tricca-logo.png"

[ -d "$REPO_DIR" ] || { echo "clone this repo to $REPO_DIR first" >&2; exit 1; }

echo "==> [1/6] hostname"
CURRENT_HOST=$(hostname)
read -rp "    Machine hostname [$CURRENT_HOST]: " NEW_HOST
NEW_HOST="${NEW_HOST:-$CURRENT_HOST}"
if [ "$NEW_HOST" != "$CURRENT_HOST" ]; then
  hostnamectl set-hostname "$NEW_HOST"
  sed -i "s/\b$CURRENT_HOST\b/$NEW_HOST/g" /etc/hosts
  echo "    hostname set to $NEW_HOST (per-machine flake config hook: systemConfigs.\"$NEW_HOST\")"
fi

echo "==> [2/6] apt packages Nix does not manage (NM daemon + desktop + splash)"
apt-get update
apt-get install -y \
  network-manager \
  xserver-xorg xinit x11-xserver-utils \
  chromium \
  onboard at-spi2-core dconf-gsettings-backend libglib2.0-bin gir1.2-atspi-2.0 dbus-bin \
  plymouth plymouth-themes armbian-plymouth-theme \
  imagemagick \
  polkitd \
  curl git jq
# polkitd (the policykit-1 metapackage was split/renamed in Debian trixie):
# without it, Moonraker warns "Unable to find DBus PolKit Interface" and
# Mainsail's own reboot/shutdown/service-restart buttons silently fail (the
# kiosk app never calls those endpoints, so this is cosmetic for normal
# operation, but Mainsail is the backup control path).
# onboard + at-spi2-core + dconf-gsettings-backend + libglib2.0-bin
# (/usr/bin/gsettings) + gir1.2-atspi-2.0 + dbus-bin: the kiosk's on-screen
# keyboard (issue #80, modules/kiosk.nix). A rig bootstrapped before it
# needs `sudo apt-get install -y onboard at-spi2-core dconf-gsettings-backend libglib2.0-bin gir1.2-atspi-2.0 dbus-bin`
# by hand; without onboard the kiosk starts as before, just with no keyboard.
# libglib2.0-bin and gir1.2-atspi-2.0 are listed explicitly because Armbian
# sets APT::Install-Recommends "0": onboard only recommends the AT-SPI
# binding, and without it auto-show can never fire (nick, 2026-12-01).

echo "==> [3/6] service user"
if ! id pipette >/dev/null 2>&1; then
  adduser --system --group --home /var/lib/autopipette --shell /usr/sbin/nologin pipette
fi
usermod -aG dialout,video,input,tty,render pipette   # serial for klipper; video/input/tty for X on tty1; render for GPU accel (panfrost renderD128)
# moonraker.service (modules/klipper.nix) adds this as a SupplementaryGroup
# on itself specifically -- not pipette generally -- so the PolicyKit rule
# in moonraker.rules can grant reboot/shutdown/service-restart to just that
# process, not to the network-facing autopipette/tapd/kiosk services that
# also run as pipette.
groupadd -f moonraker-admin

echo "==> [4/6] Determinate Nix (multi-user, flakes enabled by default)"
if ! command -v nix >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix \
    | sh -s -- install --no-confirm
  # shellcheck disable=SC1091
  . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
fi
# Grant tricca trust in the Nix daemon NOW, imperatively. modules/nix-settings.nix
# declares the same trust (nix.settings.trusted-users = ["tricca"]) but -- like the
# `switch` alias itself -- that only takes effect once a switch has already
# activated a generation containing it, and priming (below) needs this trust
# before any switch has ever run: chicken-and-egg, discovered 2026-09-08.
# Determinate Nix regenerates /etc/nix/nix.conf itself on every daemon restart
# (confirmed same day) -- nix.custom.conf is the actual, durable override file.
if ! grep -q '^trusted-users' /etc/nix/nix.custom.conf 2>/dev/null; then
  echo "trusted-users = root tricca" >> /etc/nix/nix.custom.conf
  systemctl restart nix-daemon
fi

echo "==> [5/6] first system-manager switch"
# Require the closure to already be primed from a workstation (./prime.sh) --
# an on-device build/fetch of this size has repeatedly panicked nick's kernel
# (hung_task/mmc_rescan/__mmc_claim_host under real write-volume load, on a
# brand-new SD card, even with a cpufreq mitigation applied -- see
# docs/incidents/2026-09-08-card-swap-ethernet-fix-recurring-mmc-panic.md and
# issue #22; root cause still unconfirmed, this is a proven workaround, not a
# fix). `nix build --dry-run` prints "will be built"/"will be fetched" lines
# only when something's actually missing locally; silent output means primed.
DRY_RUN_OUT=$(nix build "$REPO_DIR#systemConfigs.default" --dry-run 2>&1)
if echo "$DRY_RUN_OUT" | grep -qE "will be (built|fetched)"; then
  if [ "${FORCE_ON_DEVICE_SWITCH:-}" = "1" ]; then
    echo "    WARNING: FORCE_ON_DEVICE_SWITCH=1 -- building/fetching on-device" >&2
    echo "    anyway. This is the exact path that has panicked nick's kernel" >&2
    echo "    before. Proceeding at your own risk." >&2
  else
    echo "    Not primed yet." >&2
    echo "    From a WORKSTATION checkout of this repo, on the SAME NETWORK, run:" >&2
    echo "        ./prime.sh <this machine's IP or hostname> tricca" >&2
    echo "    then re-run this script -- it picks up from here." >&2
    echo "    Emergency-only bypass (this is the exact path that has panicked" >&2
    echo "    nick's kernel before -- see issue #22):" >&2
    echo "        FORCE_ON_DEVICE_SWITCH=1 sudo bash bootstrap.sh" >&2
    exit 1
  fi
fi
# Pin the CLI to the exact system-manager rev in flake.lock -- same reason
# as the `switch` alias (modules/aliases.nix): an unpinned `nix run
# github:numtide/system-manager` floats to upstream's latest commit, which
# can drift out of sync with the system-manager LIBRARY pinned below.
SM_REV=$(jq -r '.nodes["system-manager"].locked.rev' "$REPO_DIR/flake.lock")
# --accept-flake-config: system-manager's own flake.nix declares
# nixConfig.extra-substituters = cache.numtide.com, which carries prebuilt
# aarch64-linux binaries for the CLI. Without this flag Nix silently
# ignores that substituter ("ignoring untrusted flake configuration
# setting") and falls back to compiling the Rust CLI from source on-device
# -- rustc/lto1 OOM-kill a 1 GB CB1 outright. Bit `nick`'s bootstrap
# 2026-08-05 even WITH the rev pin above, since the pin alone doesn't
# control which substituters get trusted.
# (netplan takeover is handled declaratively: replaceExisting=true backs up
#  any stock armbian.yaml to armbian.yaml.system-manager-backup)
nix run --accept-flake-config "github:numtide/system-manager/${SM_REV}" -- switch --flake "$REPO_DIR"
netplan apply
udevadm control --reload-rules
udevadm trigger --subsystem-match=net
systemctl restart NetworkManager

echo "    Verifying services..."
sleep 5
FAILED_SERVICES=""
for svc in klipper-mcu klipper moonraker tapd autopipette kiosk mainsail-nginx; do
  if [ "$(systemctl is-active "$svc" 2>/dev/null)" != "active" ]; then
    FAILED_SERVICES="$FAILED_SERVICES $svc"
  fi
done
if [ -n "$FAILED_SERVICES" ]; then
  echo "    WARNING: not active yet:$FAILED_SERVICES" >&2
  echo "    Check with: systemctl status <service> / journalctl -u <service>" >&2
  echo "    (klipper-mcu/klipper can take a few seconds -- wait and recheck" >&2
  echo "    before assuming a real failure.)" >&2
else
  echo "    All 7 services active."
fi

echo "==> Detecting MCU serial IDs (Manta M8P -> [mcu], Octopus V1.1 -> [mcu octopus])"
# USB serial IDs are unique per physical board, so tricca-autopipette.cfg
# (shared across every machine) intentionally carries no [mcu] section --
# baking one machine's ID in there breaks every other machine's Klipper<->MCU
# connection at startup ("mcu 'mcu': Unable to connect"). Write them into
# printer.cfg instead, which the switch above just seeded fresh (first-boot
# only, then machine-owned -- never touched again by later switches).
# Each board is picked out by its chip name in /dev/serial/by-id; anything
# ambiguous prints instructions instead. Skips sections already present, so
# re-running bootstrap.sh doesn't duplicate them (issue #51).
bash "$REPO_DIR/scripts/write-mcu-serials.sh"

echo "==> Deck camera (optional)"
# A USB webcam plugged in now gets set up for streaming (issue #81); a machine
# without one is left alone. Its device path carries the camera's serial, so
# it goes in the machine-owned /etc/tricca-webcam.env, never the repo. The
# helpers were just installed by the switch above, so a login shell has them.
if ls /dev/v4l/by-id/*-video-index0 >/dev/null 2>&1; then
  bash -lc 'webcam setup' || echo "    Camera not set up. Fix it, then run: webcam setup" >&2
else
  echo "    No camera plugged in. Add one any time with: webcam setup"
fi

echo "==> [6/6] boot splash (armbianEnv.txt/initramfs live in /boot — outside system-manager's reach)"
# Owned 'tricca' plymouth theme: watermark + throbber below it. Rebuilds the
# initramfs. Legacy blob-based images (kernel <5.19) are documented in
# splash/README.md but not supported by this script.
bash "$REPO_DIR/splash/install-tricca-theme.sh" "$LOGO"
# Debian's plymouth-quit units kill the splash at multi-user — before the
# kiosk's retain-splash handoff — exposing console text. Mask them: the
# kiosk service is the only thing allowed to end the splash.
systemctl mask plymouth-quit.service plymouth-quit-wait.service
# bootlogo=true makes Armbian's boot.cmd emit "splash plymouth.ignore-serial-consoles"
# (bootlogo=false yields "splash=verbose" and plymouth never starts).
grep -q '^bootlogo=' /boot/armbianEnv.txt \
  && sed -i 's/^bootlogo=.*/bootlogo=true/' /boot/armbianEnv.txt \
  || echo 'bootlogo=true' >> /boot/armbianEnv.txt
# Clean panel: boot console to serial only, quiet kernel. Local debugging is
# then SSH/serial-only — deliberate trade for a kiosk appliance.
grep -q '^console=' /boot/armbianEnv.txt \
  && sed -i 's/^console=.*/console=serial/' /boot/armbianEnv.txt \
  || echo 'console=serial' >> /boot/armbianEnv.txt
grep -q '^extraargs=' /boot/armbianEnv.txt \
  || echo 'extraargs=quiet loglevel=0' >> /boot/armbianEnv.txt

echo
echo "Bootstrap done. Remaining per-machine steps:"
echo "  1. wifi:   sudo nmcli device wifi connect \"SSID\" password \"PASS\" ifname wlan0"
echo "             (persists in NetworkManager; credentials never enter the repo)"
echo "  2. MCU:    serial IDs auto-detected above -- if it warned, fix the USB"
echo "             devices and re-run scripts/write-mcu-serials.sh, or set them"
echo "             by hand via Mainsail's config editor"
echo "  3. camera: set up above if one was plugged in -- otherwise, or if it"
echo "             warned, run 'webcam setup' after the reboot (README 'Deck camera')"
echo "  4. reboot, then log in again — shell helpers (switch, splash-preview, ...) load"
echo "             from /etc/profile.d/tricca-aliases.sh; see README 'Shell helpers'"
echo "  5. config: after logging in again, run 'local-config setup' as tricca and add"
echo "             the deploy key it prints (README 'Local config')"
echo
echo "verify: nmcli device status   # wlan0 should read 'disconnected' or 'connected'"
