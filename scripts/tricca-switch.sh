#!/usr/bin/env bash
# Activate a primed system-manager generation without evaluating the flake on
# the machine (issue #106). Runs as root inside the detached `tricca-switch`
# unit started by the `switch` alias (modules/aliases.nix), so a dropped SSH
# session can't cut it between register and activate (2026-12-01 incident).
#
#   tricca-switch.sh <logfile> [store-path]
#
# With no store path it activates the one prime.sh recorded in
# $STATE/primed (path=..., commit=...), and only if /opt/cb1-autopipette is
# still on that commit. A given store path is activated as-is.
#
# Exit codes, also written to the log as "RESULT: ...":
#   0 ok           activated, machine healthy
#   1 failed       nothing activated (refused, or register failed)
#   2 rolled-back  activate failed; the previous generation was re-activated
#   3 unhealthy    activated, but the health check failed (no rollback:
#                  Klipper faults are often unrelated to the new generation)
#
# The paths and helper commands can be overridden; the tests do.
set -uo pipefail

LOG="${1:?usage: tricca-switch.sh <logfile> [store-path]}"
WANT="${2:-}"
PROFILE="${TRICCA_SWITCH_PROFILE:-/nix/var/nix/profiles/system-manager-profiles/system-manager}"
STATE="${TRICCA_SWITCH_STATE:-/var/lib/tricca-switch}"
REPO="${TRICCA_SWITCH_REPO:-/opt/cb1-autopipette}"
IO_TUNING="${TRICCA_SWITCH_IO_TUNING:?}"
SAMPLER="${TRICCA_SWITCH_SAMPLER:?}"
HEALTH="${TRICCA_SWITCH_HEALTH:?}"

mkdir -p "$(dirname "$LOG")"
exec > >(tee -a "$LOG") 2>&1

result() { # $1 = exit code, $2 = word
  echo "RESULT: $2"
  exit "$1"
}

# ── Which generation ──────────────────────────────────────────────────────
if [ -n "$WANT" ]; then
  path="$WANT"
  echo "Activating the given store path: $path"
else
  if [ ! -r "$STATE/primed" ]; then
    echo "Nothing primed: from a workstation checkout run ./prime.sh <this machine> tricca" >&2
    result 1 failed
  fi
  path=$(sed -n 's/^path=//p' "$STATE/primed")
  commit=$(sed -n 's/^commit=//p' "$STATE/primed")
  head=$(git -c safe.directory="$REPO" -C "$REPO" rev-parse HEAD 2>/dev/null)
  if [ "$head" != "$commit" ]; then
    echo "The primed build is for commit ${commit:0:7}, but $REPO is at ${head:0:7}:" >&2
    echo "re-prime from a workstation checkout on the same commit (./prime.sh)." >&2
    result 1 failed
  fi
  echo "Activating the primed build of ${commit:0:7}: $path"
fi
if [ ! -x "$path/bin/register-profile" ] || [ ! -x "$path/bin/activate" ]; then
  echo "$path isn't a system-manager generation in this store: re-prime (./prime.sh)." >&2
  result 1 failed
fi
prev=$(readlink -f "$PROFILE" 2>/dev/null || true)
echo "Previous generation: ${prev:-none}"

# ── Switch, with the same safety steps as before #106 ─────────────────────
systemctl stop kiosk autopipette
"$IO_TUNING"
stopfile="$LOG.stop"
rm -f "$stopfile"
"$SAMPLER" "$LOG.health" "$stopfile" &

rc=0
word=ok
if ! "$path/bin/register-profile"; then
  echo "register failed: the profile still points at the previous generation." >&2
  rc=1 word=failed
elif ! "$path/bin/activate"; then
  echo "activate failed." >&2
  if [ -n "$prev" ] && [ -x "$prev/bin/activate" ]; then
    echo "Rolling back to $prev" >&2
    if "$prev/bin/register-profile" && "$prev/bin/activate"; then
      echo "rolled back to the previous generation." >&2
      rc=2 word=rolled-back
    else
      echo "ROLLBACK FAILED: run $PROFILE/bin/activate by hand." >&2
      rc=1 word=failed
    fi
  else
    echo "No previous generation to roll back to: run $PROFILE/bin/activate by hand." >&2
    rc=1 word=failed
  fi
fi

touch "$stopfile"
sleep "${TRICCA_SWITCH_SAMPLER_GRACE:-6}"
rm -f "$stopfile"
systemctl start autopipette kiosk

if ! "$HEALTH" && [ "$rc" -eq 0 ]; then
  rc=3 word=unhealthy
fi
result "$rc" "$word"
