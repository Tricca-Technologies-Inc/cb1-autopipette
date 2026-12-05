#!/usr/bin/env bash
# What the "AutoPipette" desktop shortcut runs (workstation/setup.sh makes
# it): mount each rig's local config at ~/rigs/<rig> and the first rig's
# config schemas at /etc/tricca-autopipette/schemas (sshfs, over the SSH key
# setup.sh copied), then open ~/autopipette.code-workspace in VS Code.
#
# A rig that's offline is skipped with a message; its folder shows empty
# until you open the shortcut again. Already-mounted folders are left alone.
set -uo pipefail

CONF="$HOME/.config/tricca-workstation"
ROOT=/var/lib/autopipette/.config/tricca-autopipette
SCHEMAS=/etc/tricca-autopipette/schemas
# Reconnect after a Wi-Fi blip instead of leaving a dead mount.
OPTS=reconnect,ServerAliveInterval=15,ServerAliveCountMax=3

first=
while read -r rig; do
  [ -n "$rig" ] || continue
  dir="$HOME/rigs/$rig"
  mkdir -p "$dir"
  if mountpoint -q "$dir"; then
    echo "$rig: already mounted"
  elif sshfs -o "$OPTS,ConnectTimeout=5" "$rig:$ROOT" "$dir"; then
    echo "$rig: mounted at $dir"
  else
    echo "$rig: not reachable, skipped (open the shortcut again once it is)"
    continue
  fi
  if [ -z "$first" ]; then
    first=$rig
    mountpoint -q "$SCHEMAS" || sshfs -o "$OPTS,ro" "$rig:$SCHEMAS" "$SCHEMAS" \
      || echo "$rig: schemas not mounted (validation off)"
  fi
done <"$CONF/rigs"

exec code "$HOME/autopipette.code-workspace"
