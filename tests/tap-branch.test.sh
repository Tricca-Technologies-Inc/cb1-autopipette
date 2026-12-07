#!/usr/bin/env bash
# Off-device tests for scripts/tap-branch.sh (issues #123, #129): a local
# git repo stands in for Tricca_AutoPipette, with fake systemctl,
# systemd-run, curl, journalctl and sleep. Run by the flake check `tap-branch`, or directly:
#   bash tests/tap-branch.test.sh [path/to/tap-branch.sh]
set -euo pipefail

SCRIPT="$(realpath "${1:-$(dirname "$0")/../scripts/tap-branch.sh}")"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export HOME="$WORK/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global user.email test@example.com
git config --global user.name test
git config --global init.defaultBranch main

# The "app" repo: main has both packages, feat/x changes a file, broken has
# no src/.
UP="$WORK/upstream"
git init -q "$UP"
mkdir -p "$UP/src/tricca_autopipette" "$UP/src/autopipette_kiosk"
echo main >"$UP/src/tricca_autopipette/__init__.py"
touch "$UP/src/autopipette_kiosk/__init__.py"
git -C "$UP" add -A
git -C "$UP" commit -qm "main commit"
git -C "$UP" checkout -qb feat/x
echo branch >"$UP/src/tricca_autopipette/__init__.py"
git -C "$UP" commit -qam "branch commit"
git -C "$UP" checkout -q --orphan broken
git -C "$UP" rm -rqf .
echo x >"$UP/README"
git -C "$UP" add README
git -C "$UP" commit -qm "no src"
git -C "$UP" checkout -q main

mkdir -p "$WORK/bin"
cat >"$WORK/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >>"$WORK/calls"
case "$1" in
  is-active)
    if [ -f "$WORK/down-once" ]; then
      rm "$WORK/down-once"
      [ "$2" = -q ] || echo failed
      exit 3
    fi
    if [ -n "${FAKE_DOWN:-}" ]; then
      [ "$2" = -q ] || echo failed
      exit 3
    fi
    [ "$2" = -q ] || echo active
    ;;
esac
EOF
cat >"$WORK/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >>"$WORK/calls"
[ -n "${FAKE_STATE:-}" ] || exit 7
printf '{"result":{"status":{"print_stats":{"state":"%s"}}}}\n' "$FAKE_STATE"
EOF
cat >"$WORK/bin/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "journalctl $*" >>"$WORK/calls"
echo "fake journal line"
EOF
# Runs the unit's command in the foreground, with only its --setenv
# variables, so the tests can check what the detached run did.
cat >"$WORK/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
echo "systemd-run $*" >>"$WORK/calls"
envs=()
while [ "$1" != -- ]; do
  case "$1" in --setenv=*) envs+=("${1#--setenv=}") ;; esac
  shift
done
shift
env -i WORK="$WORK" FAKE_DOWN="${FAKE_DOWN:-}" FAKE_STATE="${FAKE_STATE:-}" "${envs[@]}" "$@" \
  >>"$WORK/unit-out" 2>&1 || true
EOF
printf '#!/usr/bin/env bash\n' >"$WORK/bin/sleep"
# The build sandbox has no /usr/bin/env, so point the fakes at this bash.
sed -i "1s|.*|#!$BASH|" "$WORK/bin"/*
chmod +x "$WORK/bin"/*
export PATH="$WORK/bin:$PATH" WORK
export DEV="$WORK/tap-dev" DROPIN_ROOT="$WORK/run" REPO_URL="$UP" SETTLE=0
export RESULT_DIR="$WORK/result"
LAST="$RESULT_DIR/last"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}
run() { # run <expected-exit> args...; output in $WORK/out
  local want=$1 rc=0
  shift
  : >"$WORK/calls"
  bash "$SCRIPT" "$@" >"$WORK/out" 2>&1 || rc=$?
  [ "$rc" = "$want" ] || {
    cat "$WORK/out" >&2
    fail "tap-branch $* exited $rc, wanted $want"
  }
}
has() { grep -qF -- "$1" "$WORK/out" || {
  cat "$WORK/out" >&2
  fail "output lacks: $1"
}; }
result() { jq -r "$1" "$LAST"; }
is() { [ "$(result "$1")" = "$2" ] || fail "$1 is $(result "$1"), wanted $2"; }
called() { grep -qF -- "$1" "$WORK/calls" || fail "no call: $1"; }
not_called() { ! grep -qF -- "$1" "$WORK/calls" || fail "unexpected call: $1"; }

# Status on a pinned machine.
FAKE_STATE=standby run 0
has "Running the pinned build"
has "tapd         active"

# Switch to a branch: checkout, drop-ins for both units, restarts.
FAKE_STATE=standby run 0 feat/x
[ "$(cat "$DEV/src/tricca_autopipette/__init__.py")" = branch ] || fail "branch not checked out"
for u in tapd autopipette; do
  grep -qx "Environment=PYTHONPATH=$DEV/src" "$DROPIN_ROOT/$u.service.d/tap-branch.conf" ||
    fail "$u drop-in missing PYTHONPATH"
done
called "systemctl daemon-reload"
called "systemctl restart tapd autopipette"
called "systemctl restart kiosk"
has "Running branch feat/x"
has "branch commit"
rev=$(git -C "$UP" rev-parse --short=7 feat/x)
grep -qx "Environment=TAP_BRANCH=feat/x" "$DROPIN_ROOT/tapd.service.d/tap-branch.conf" ||
  fail "drop-in missing TAP_BRANCH"
grep -qx "Environment=TAP_BRANCH_REV=$rev" "$DROPIN_ROOT/tapd.service.d/tap-branch.conf" ||
  fail "drop-in missing TAP_BRANCH_REV"
[ ! -e "$LAST" ] || fail "an interactive switch wrote a result file"

# Status names the branch.
run 0
has "Running branch feat/x"

# Refuses while a job runs, and leaves the drop-ins alone.
FAKE_STATE=printing run 1 --pinned
has "A job is printing"
not_called "systemctl restart"
[ -f "$DROPIN_ROOT/tapd.service.d/tap-branch.conf" ] || fail "drop-in removed during refusal"
FAKE_STATE=paused run 1 main
has "A job is paused"

# Fails closed when Moonraker doesn't answer; --force overrides.
run 1 --pinned
has "Can't read the job state"
not_called "systemctl restart"
run 0 --pinned --force
not_called "curl"

# Back to pinned: drop-ins gone, restarted.
[ ! -e "$DROPIN_ROOT/tapd.service.d" ] || fail "tapd drop-in dir left behind"
[ ! -e "$DROPIN_ROOT/autopipette.service.d" ] || fail "autopipette drop-in dir left behind"
has "Running the pinned build"

# Unknown branch and bad names change nothing.
FAKE_STATE=standby run 1 no-such-branch
has "No branch no-such-branch"
[ ! -e "$DROPIN_ROOT/tapd.service.d" ] || fail "drop-in written for missing branch"
FAKE_STATE=standby run 1 'bad..name'
has "Not a valid branch name"
FAKE_STATE=standby run 1 'dev/50%'
has "Not a valid branch name"

# A branch without the packages is refused before any drop-in.
FAKE_STATE=standby run 1 broken
has "has no src/tricca_autopipette"
[ ! -e "$DROPIN_ROOT/tapd.service.d" ] || fail "drop-in written for broken branch"

# A branch already cloned picks up new commits.
git -C "$UP" checkout -q feat/x
echo newer >"$UP/src/tricca_autopipette/__init__.py"
git -C "$UP" commit -qam "newer commit"
git -C "$UP" checkout -q main
FAKE_STATE=complete run 0 feat/x
[ "$(cat "$DEV/src/tricca_autopipette/__init__.py")" = newer ] || fail "re-fetch didn't update"
has "newer commit"

# A service that won't start: journal shown, pointer to --pinned, exit 1.
FAKE_STATE=standby FAKE_DOWN=1 run 1 main
has "fake journal line"
has "tap-branch --pinned"

# --list: every branch with its hash; an unreachable repository is an error.
run 0 --list
has "main $(git -C "$UP" rev-parse main)"
has "feat/x $(git -C "$UP" rev-parse feat/x)"
has "broken "
REPO_URL="$WORK/nowhere" run 1 --list
has "Can't reach the source repository"

# --detach: checks here, then the switch runs as the transient unit.
rm -rf "$DEV" "$LAST"
FAKE_STATE=standby run 0 --detach feat/x
has "Switching to branch feat/x in the background"
called "systemd-run --unit=tap-branch --collect"
called "--setenv=TAP_BRANCH_DETACHED=1"
is .target feat/x
is .rev "$(git -C "$UP" rev-parse --short=7 feat/x)"
is .ok true
is .reverted false
[ -f "$DROPIN_ROOT/tapd.service.d/tap-branch.conf" ] || fail "detached switch left no drop-in"

# Refusals that need no network come back to the caller, before any unit.
rm -f "$LAST"
FAKE_STATE=printing run 1 --detach main
has "A job is printing"
not_called "systemd-run"
FAKE_STATE=standby run 1 --detach 'bad..name'
has "Not a valid branch name"
not_called "systemd-run"
[ ! -e "$LAST" ] || fail "a refusal wrote a result file"

# Errors inside the unit land in the result file, running state untouched.
FAKE_STATE=standby run 0 --detach no-such-branch
is .ok false
is .message "No branch no-such-branch on $UP"
grep -qx "Environment=TAP_BRANCH=feat/x" "$DROPIN_ROOT/tapd.service.d/tap-branch.conf" ||
  fail "a failed detached fetch changed the drop-in"

# A detached branch that won't start goes back to pinned by itself.
touch "$WORK/down-once"
FAKE_STATE=standby run 0 --detach main
is .target main
is .ok false
is .reverted true
is .message "Switch to main failed; back on the pinned build."
result .log | grep -qF "fake journal line" || fail "result has no journal"
[ ! -e "$DROPIN_ROOT/tapd.service.d" ] || fail "revert left the drop-in"

# ...and says so if the pinned build doesn't start either.
FAKE_STATE=standby FAKE_DOWN=1 run 0 --detach main
is .reverted true
is .message "Switch to main failed, and the pinned build didn't start either."

# --pinned --detach.
FAKE_STATE=standby run 0 feat/x
FAKE_STATE=standby run 0 --pinned --detach
is .target pinned
is .ok true
[ ! -e "$DROPIN_ROOT/tapd.service.d" ] || fail "detached --pinned left the drop-in"

# --detach needs exactly one target.
run 1 --detach
has "--detach needs a branch or --pinned"
run 1 --detach --list
has "--detach needs a branch or --pinned"
run 1 --detach a b
has "--detach needs a branch or --pinned"

# Usage errors.
run 1 --bogus
has "Unknown option"
run 0 --help
has "tap-branch --pinned"

echo "tap-branch tests: all passed"
