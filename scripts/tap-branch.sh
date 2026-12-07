#!/usr/bin/env bash
# Run tapd and the kiosk from a Tricca_AutoPipette branch instead of the
# build flake.lock pins, or go back to the pinned build (issue #123).
#
#   tap-branch <branch>   check out origin/<branch> in /opt/tap-dev and run it
#   tap-branch --pinned   go back to the pinned build
#   tap-branch            show which one is running
#   tap-branch --list     list the source repository's branches (name hash)
#   --detach              with <branch> or --pinned: switch in the background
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
# --detach is for the kiosk's branch switch (issue #129). The switch
# restarts the kiosk's own backend, so it runs as a transient systemd unit
# (`tap-branch.service`) rather than in the caller's cgroup, which the
# restart would kill. The name and job checks still run first, so the
# caller gets those refusals straight away. A detached switch to a branch
# that then fails to start goes back to the pinned build by itself, since
# nobody is at a terminal to read the log. Every detached run writes its
# outcome as JSON to /run/tap-branch/last, for the kiosk to show once it
# reconnects.
#
# The drop-ins also set TAP_BRANCH and TAP_BRANCH_REV, next to the
# TAP_BUILD_REV the Nix build gives tapd, so the app can say what it runs.
#
# Runs as root: the wrapper in flake.nix (tapBranchTool) re-runs itself
# under sudo; modules/tap-branch.sudoers lets the kiosk's user run the
# --list and --detach forms without a password. DEV, DROPIN_ROOT, REPO_URL,
# MOONRAKER, SETTLE and RESULT_DIR override the real locations and wait;
# only the tests use them.
set -euo pipefail

DEV="${DEV:-/opt/tap-dev}"
DROPIN_ROOT="${DROPIN_ROOT:-/run/systemd/system}"
REPO_URL="${REPO_URL:-https://github.com/Tricca-Technologies-Inc/Tricca_AutoPipette}"
MOONRAKER="${MOONRAKER:-http://127.0.0.1:7125}"
SETTLE="${SETTLE:-5}"
RESULT_DIR="${RESULT_DIR:-/run/tap-branch}"
DETACHED="${TAP_BRANCH_DETACHED:-0}"
UNITS=(tapd autopipette)
DROPIN_NAME=tap-branch.conf

dropin() { echo "$DROPIN_ROOT/$1.service.d/$DROPIN_NAME"; }

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; }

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

# What this run switches to, for messages and the result file.
TARGET=""
REV=""
describe() {
  if [ "$TARGET" = pinned ]; then
    echo "the pinned build"
  else
    echo "branch $TARGET${REV:+ ($REV)}"
  fi
}

# The outcome of a detached run, for the kiosk; a no-op otherwise.
record() { # record <ok> <reverted> <message> [log]
  [ "$DETACHED" = 1 ] || return 0
  mkdir -p "$RESULT_DIR"
  jq -n --arg target "$TARGET" --arg rev "$REV" \
    --argjson ok "$1" --argjson reverted "$2" \
    --arg message "$3" --arg log "${4:-}" --arg finished "$(date -Is)" \
    '{target: $target, rev: $rev, ok: $ok, reverted: $reverted,
      message: $message, log: $log, finished: $finished}' >"$RESULT_DIR/last.tmp"
  chmod 644 "$RESULT_DIR/last.tmp"
  mv -f "$RESULT_DIR/last.tmp" "$RESULT_DIR/last"
}

# A refusal or error once the switch has started.
die() {
  echo "$1" >&2
  record false false "$1"
  exit 1
}

remove_dropins() {
  local u
  for u in "${UNITS[@]}"; do
    rm -f "$(dropin "$u")"
    rmdir "$DROPIN_ROOT/$u.service.d" 2>/dev/null || true
  done
}

restart() {
  systemctl daemon-reload
  systemctl restart "${UNITS[@]}"
  systemctl restart kiosk || true
  sleep "$SETTLE"
  systemctl is-active -q "${UNITS[@]}"
}

# Restart onto the new drop-ins and check the services came up.
apply() {
  if restart; then
    status
    record true false "Running $(describe)."
    return 0
  fi
  local log
  log=$(journalctl -u tapd -u autopipette -n 30 --no-pager 2>&1 || true)
  echo "$log" >&2
  echo >&2
  if [ "$DETACHED" = 1 ] && [ "$TARGET" != pinned ]; then
    echo "A service failed to start (log above). Going back to the pinned build." >&2
    remove_dropins
    if restart; then
      record false true "Switch to $TARGET failed; back on the pinned build." "$log"
    else
      record false true "Switch to $TARGET failed, and the pinned build didn't start either." "$log"
    fi
    exit 1
  fi
  echo "A service failed to start (log above). Back to the pinned build:" >&2
  echo "  tap-branch --pinned" >&2
  record false false "$(describe) failed to start." "$log"
  exit 1
}

pinned() {
  TARGET=pinned
  refuse_during_run
  remove_dropins
  apply
}

# Git's rules, plus a plain character set: the name goes into systemd
# Environment= lines (where % is a specifier) and the sudoers rule's regex.
check_name() {
  if ! [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] ||
    ! git check-ref-format --branch "$1" >/dev/null 2>&1; then
    echo "Not a valid branch name: $1" >&2
    exit 1
  fi
}

branch() {
  local name=$1
  TARGET=$name
  check_name "$name"
  refuse_during_run

  if [ ! -d "$DEV/.git" ]; then
    git clone -q "$REPO_URL" "$DEV" || die "Can't reach the source repository ($REPO_URL)."
  fi
  # Checked before the fetch so a typo'd branch leaves the running state alone.
  if ! git -C "$DEV" fetch -q origin "refs/heads/$name"; then
    die "No branch $name on $REPO_URL"
  fi
  git -C "$DEV" checkout -q -f --detach FETCH_HEAD
  git -C "$DEV" clean -qfdx
  # Seven characters, like the TAP_BUILD_REV Nix gives tapd, so the two
  # read alike side by side (git's own abbreviation can be longer).
  REV=$(git -C "$DEV" rev-parse --short=7 HEAD)
  if [ ! -d "$DEV/src/tricca_autopipette" ] || [ ! -d "$DEV/src/autopipette_kiosk" ]; then
    die "$name has no src/tricca_autopipette and src/autopipette_kiosk; not switching."
  fi
  chmod -R a+rX "$DEV"

  local subject u
  subject=$(git -C "$DEV" log -1 --format=%s)
  for u in "${UNITS[@]}"; do
    mkdir -p "$DROPIN_ROOT/$u.service.d"
    {
      printf '# tap-branch: %s (%s %s)\n[Service]\n' "$name" "$REV" "$subject"
      printf 'Environment=PYTHONPATH=%s/src\n' "$DEV"
      printf 'Environment=TAP_BRANCH=%s\n' "$name"
      printf 'Environment=TAP_BRANCH_REV=%s\n' "$REV"
    } >"$(dropin "$u")"
  done
  apply
  echo "For tap on this machine too: PYTHONPATH=$DEV/src tap"
}

list() {
  local out hash ref
  out=$(timeout 30 git ls-remote "$REPO_URL" 'refs/heads/*' 2>/dev/null) || {
    echo "Can't reach the source repository ($REPO_URL)." >&2
    exit 1
  }
  [ -n "$out" ] || return 0
  while read -r hash ref; do
    echo "${ref#refs/heads/} $hash"
  done <<<"$out"
}

# Re-run this command, minus --detach, as a transient unit: the switch
# restarts the caller's service. The refusals that need no network run here
# first, so the caller sees them; the unit checks the job state again.
detach() { # detach <branch> | detach --pinned
  if [ "$1" = --pinned ]; then
    TARGET=pinned
  else
    TARGET=$1
    check_name "$1"
  fi
  refuse_during_run
  local env=(PATH HOME DEV DROPIN_ROOT REPO_URL MOONRAKER SETTLE RESULT_DIR) setenv=() v
  for v in "${env[@]}"; do
    setenv+=("--setenv=$v=${!v:-}")
  done
  local force=()
  [ "$FORCE" = 1 ] && force=(--force)
  if ! systemd-run --unit=tap-branch --collect --quiet \
    "${setenv[@]}" --setenv=TAP_BRANCH_DETACHED=1 \
    -- "$BASH" "$0" "$1" "${force[@]+"${force[@]}"}"; then
    echo "Couldn't start the switch (another one may still be running)." >&2
    exit 1
  fi
  echo "Switching to $(describe) in the background; the result goes to $RESULT_DIR/last."
}

FORCE=0
DETACH=0
args=()
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    --detach) DETACH=1 ;;
    *) args+=("$a") ;;
  esac
done
set -- "${args[@]+"${args[@]}"}"

if [ "$DETACH" = 1 ]; then
  if [ $# != 1 ] || { [ "$1" != --pinned ] && [ "${1#-}" != "$1" ]; }; then
    echo "--detach needs a branch or --pinned (see tap-branch --help)" >&2
    exit 1
  fi
  detach "$1"
  exit 0
fi

case "${1:-}" in
  "") status ;;
  -h | --help) usage ;;
  --pinned) pinned ;;
  --list) list ;;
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
