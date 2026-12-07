#!/usr/bin/env bash
# Run tapd and the kiosk from a Tricca_AutoPipette branch instead of the
# build flake.lock pins, or go back to the pinned build (issue #123).
#
#   tap-branch <branch>   check out origin/<branch> in /opt/tap-dev and run it
#   tap-branch --pinned   go back to the pinned build
#   tap-branch            show which one is running
#
# The branch's src/ goes ahead of the installed package through PYTHONPATH,
# set by runtime drop-ins for tapd and autopipette under /run, so a reboot
# also returns to the pinned build. The kiosk is restarted too, since its
# start clears Chromium's cache of the old pages.
#
# Limits: the installed Python env is reused, so a branch that adds a
# dependency won't start (that still needs a full build and prime). The
# `tap` shell stays on the pinned code; for the branch there, run
# `PYTHONPATH=/opt/tap-dev/src tap`.
#
# Refuses to restart tapd while Moonraker reports a job printing or paused,
# or when it can't tell (--force skips that check).
#
# Runs as root: the wrapper in flake.nix (tapBranchTool) re-runs itself
# under sudo. DEV, DROPIN_ROOT, REPO_URL, MOONRAKER and SETTLE override the real
# locations and wait; only the tests use them.
set -euo pipefail

DEV="${DEV:-/opt/tap-dev}"
DROPIN_ROOT="${DROPIN_ROOT:-/run/systemd/system}"
REPO_URL="${REPO_URL:-https://github.com/Tricca-Technologies-Inc/Tricca_AutoPipette}"
MOONRAKER="${MOONRAKER:-http://127.0.0.1:7125}"
SETTLE="${SETTLE:-5}"
UNITS=(tapd autopipette)
DROPIN_NAME=tap-branch.conf

dropin() { echo "$DROPIN_ROOT/$1.service.d/$DROPIN_NAME"; }

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }

status() {
  local f
  f=$(dropin tapd)
  if [ -f "$f" ]; then
    echo "Running branch $(sed -n 's/^# tap-branch: //p' "$f")"
  else
    echo "Running the pinned build"
  fi
  local u
  for u in "${UNITS[@]}" kiosk; do
    printf '  %-12s %s\n' "$u" "$(systemctl is-active "$u" || true)"
  done
}

# A restart drops tapd's Moonraker connection mid-protocol, so check the job
# state first. Fails closed: an answer that isn't a known idle state refuses.
refuse_during_run() {
  [ "$FORCE" = 1 ] && return 0
  local state
  state=$(curl -fsS --max-time 5 "$MOONRAKER/printer/objects/query?print_stats=state" 2>/dev/null |
    jq -r '.result.status.print_stats.state // empty' 2>/dev/null) || state=""
  case "$state" in
    standby | complete | cancelled | error) return 0 ;;
    printing | paused)
      echo "A job is $state. Not restarting tapd; cancel it or wait for it to finish." >&2
      ;;
    *)
      echo "Can't read the job state from Moonraker ($MOONRAKER)." >&2
      echo "If nothing is running, retry with --force." >&2
      ;;
  esac
  exit 1
}

restart() {
  systemctl daemon-reload
  systemctl restart "${UNITS[@]}"
  systemctl restart kiosk || true
  sleep "$SETTLE"
  if ! systemctl is-active -q "${UNITS[@]}"; then
    journalctl -u tapd -u autopipette -n 30 --no-pager >&2 || true
    echo >&2
    echo "A service failed to start (log above). Back to the pinned build:" >&2
    echo "  tap-branch --pinned" >&2
    exit 1
  fi
  status
}

pinned() {
  refuse_during_run
  local u
  for u in "${UNITS[@]}"; do
    rm -f "$(dropin "$u")"
    rmdir "$DROPIN_ROOT/$u.service.d" 2>/dev/null || true
  done
  restart
}

branch() {
  local name=$1
  if ! git check-ref-format --branch "$name" >/dev/null 2>&1; then
    echo "Not a valid branch name: $name" >&2
    exit 1
  fi
  refuse_during_run

  if [ ! -d "$DEV/.git" ]; then
    git clone -q "$REPO_URL" "$DEV"
  fi
  # Checked before the fetch so a typo'd branch leaves the running state alone.
  if ! git -C "$DEV" fetch -q origin "refs/heads/$name"; then
    echo "No branch $name on $REPO_URL" >&2
    exit 1
  fi
  git -C "$DEV" checkout -q -f --detach FETCH_HEAD
  git -C "$DEV" clean -qfdx
  if [ ! -d "$DEV/src/tricca_autopipette" ] || [ ! -d "$DEV/src/autopipette_kiosk" ]; then
    echo "$name has no src/tricca_autopipette and src/autopipette_kiosk; not switching." >&2
    exit 1
  fi
  chmod -R a+rX "$DEV"

  local rev u
  rev=$(git -C "$DEV" log -1 --format='%h %s')
  for u in "${UNITS[@]}"; do
    mkdir -p "$DROPIN_ROOT/$u.service.d"
    printf '# tap-branch: %s (%s)\n[Service]\nEnvironment=PYTHONPATH=%s/src\n' \
      "$name" "$rev" "$DEV" >"$(dropin "$u")"
  done
  restart
  echo "For tap on this machine too: PYTHONPATH=$DEV/src tap"
}

FORCE=0
args=()
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    *) args+=("$a") ;;
  esac
done
set -- "${args[@]+"${args[@]}"}"

case "${1:-}" in
  "") status ;;
  -h | --help) usage ;;
  --pinned) pinned ;;
  -*)
    echo "Unknown option: $1 (see tap-branch --help)" >&2
    exit 1
    ;;
  *)
    if [ $# -gt 1 ]; then
      usage >&2
      exit 1
    fi
    branch "$1"
    ;;
esac
