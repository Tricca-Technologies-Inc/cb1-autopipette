# CLAUDE.md — Tricca AutoPipette CB1 deployment

Declarative deployment for BIGTREETECH CB1 (Armbian) lab machines running the
Tricca AutoPipette: a Klipper pipette gantry (Manta M8P V2.0) driven by a
FastAPI backend, presented to non-technical users via a Chromium kiosk on the
machine's touchscreen. This repo IS the machine spec; the conversation that
built it doubles as design history, and README.md is the operator doc.

## The three repos

| Repo | Role | Pinned as |
|---|---|---|
| this one (`/opt/cb1-autopipette` on machines) | system config: flake + modules + bootstrap | — |
| `Tricca-Technologies-Inc/Tricca_AutoPipette` | Python app: `tricca_autopipette` (cmd2 shell, `tap` script) + `autopipette_kiosk` (FastAPI, port 8000) | flake input `tricca-src` |
| `Tricca-Technologies-Inc/Tricca_Autopipette_Configs` | printer.cfg + mainsail.cfg + tricca-autopipette.cfg macros | flake input `printer-cfgs` |

## Architecture (do not re-litigate — rationale is in `docs/adr/`)

- Armbian base + apt for: kernel, NetworkManager, Xorg, Chromium, plymouth.
  Kernel updates are TAKEN (owner's security requirement), treated as
  maintenance events with a verification reboot. Everything else is Nix
  via numtide/system-manager (`systemConfigs.default`; per-machine hook:
  `systemConfigs."<hostname>"`). See
  [ADR-0001](docs/adr/0001-apt-vs-nix-boundary.md).
- Services: klipper-mcu (host MCU, same pinned src as klippy), klipper,
  moonraker, mainsail-nginx (kiosk on :80, Mainsail on :8001, both also
  proxying Moonraker's API and the deck camera at /webcam/), webcam (ustreamer, only on rigs with a camera), tapd (control daemon, owns the
  Moonraker connection), autopipette (:8000, thin kiosk client of tapd's
  control-plane websocket), kiosk, tailscaled + tailscale-serve (remote
  access: kiosk/camera on :443, Mainsail on :8443, tailnet only; ADR-0012; being replaced by Cloudflare, #153),
  plus /etc files and shell helpers.
- Operator config editing: tapd's local config root
  (`/var/lib/autopipette/.config/tricca-autopipette`, group `pipette`,
  linked at `~tricca/.config/...`) is a git checkout of the machine's
  branch in the private `tricca-autopipette-local-config` repo
  (modules/local-config.nix, `local-config setup`); config JSON Schemas
  land at `/etc/tricca-autopipette/schemas` (modules/schemas.nix). People
  edit from a Windows/WSL workstation (`workstation/setup.sh`, desktop
  shortcut → `workstation/open.sh`: VS Code in WSL, rig config over
  sshfs) or VS Code Remote-SSH. See README "Workstation setup" and
  "Local config".
- tapd (from tricca-src) is a long-running control daemon holding the
  single persistent Moonraker connection; `tap` (interactive shell) and
  the kiosk are both thin clients of its control-plane websocket
  (ws://127.0.0.1:8765/control) instead of talking to Moonraker or
  spawning subprocesses themselves. Needs
  `AUTOPIPETTE_REPO_ROOT=/var/lib/autopipette` (modules/tapd.nix) since
  tricca_autopipette's path defaults assume a src-layout checkout, which
  breaks for any installed package. See
  [ADR-0002](docs/adr/0002-tapd-control-plane-daemon.md).
- tty2-tty6 are debug consoles (modules/tricca-console.nix): all autolog in
  as `tricca` (the existing admin/SSH account, no password). Ctrl+Alt+F2
  (tty2) execs `tap` instead of a normal shell — a fast path back to
  control if the kiosk (tty1) is misbehaving. Ctrl+Alt+F3..F6 (tty3-tty6)
  land in a normal shell instead, so `tap` can run on tty2 while
  journalctl/htop/etc. run alongside it on another VT. `tap` is also on
  every shell's PATH as the one-binary `tapCli` wrapper in flake.nix,
  never `triccaEnv` itself, plus a `/usr/local/bin/tap` link for
  non-login `ssh <rig> tap` (issue #74, hard-won rule 12). See
  [ADR-0003](docs/adr/0003-tty2-debug-console-without-passwd-change.md).
- Board firmware drifts from the host's pinned Klipper version over time
  ("MCU has deprecated code" warnings) since it's flashed once and never
  auto-updated. So it's built from the same pinned source for both boards:
  `mantaFirmware` (Manta M8P V2.0, STM32H723) and `octopusFirmware`
  (Octopus V1.1, STM32F446, issue #49), flashed over USB DFU by
  `flash-manta` and `flash-octopus` (issue #50) respectively. Each helper
  must identify exactly its own board (chip-name glob / exact `serial:`
  path), never a bare `usb-Klipper_*` glob. See
  [ADR-0004](docs/adr/0004-manta-firmware-rebuilt-from-pinned-source.md).
- Axis-expansion topology: the six plate drawers (axes U V W A B C) run on
  a BTT Octopus V1.1 (non-Pro, F446) as a second USB Klipper MCU
  (`[mcu octopus]`); the M8P stays a USB MCU (`[mcu]`) with the plunger
  (axis P) and servo; host MCU `[mcu CB1]` unchanged. EBB42 + M8P CAN
  bridge deferred (owner, 2026-10-26; issues #55/#56). `bootstrap.sh`
  writes both MCU sections by chip name (issue #51). MCU serial IDs never
  enter the repo, `docs/machines/` included. Operator notes (drawer `G28`,
  interlock refusals, E-stop recovery) in README; per-machine record
  template in `docs/machines/README.md`. See
  [ADR-0011](docs/adr/0011-octopus-v1.1-second-usb-mcu-for-plate-drawers.md).
- printer.cfg seeds ONCE from printer-cfgs into /var/lib/moonraker/config/,
  then is machine-owned (SAVE_CONFIG + Mainsail editor rewrite it). See
  [ADR-0005](docs/adr/0005-printer-cfg-seed-once-then-machine-owned.md).
- Wifi: NetworkManager persistent profile, created manually per machine.
  Credentials never enter the repo. netplan is nix-owned (replaceExisting).
  See [ADR-0006](docs/adr/0006-wifi-credentials-never-in-repo.md).
- Boot: black → tricca plymouth theme (logo, throbber below) → logo holds
  (plymouth-quit units neutralized; kiosk pre-script quits with
  --retain-splash) → sub-second white blink → kiosk. Do not reopen
  splash/flash work unless explicitly asked. See
  [ADR-0007](docs/adr/0007-boot-splash-white-blink-closed.md).
- CI (`.github/workflows/ci.yml`) builds `systemConfigs.default` (whose
  closure includes every `packages.aarch64-linux.*`) for real on a
  GitHub-hosted native arm64 runner (`ubuntu-26.04-arm`; was QEMU on x86
  until 2026-09-23). `lint` + `flake-check` are required on `main`. Docs-only
  changes (`docs/**`, `*.md`) skip the build steps but still pass;
  `/nix/store` is cached (saved from `main` only); a weekly Monday run
  builds cold to prove from-scratch builds. No self-hosted runner on marie. See
  [ADR-0008](docs/adr/0008-ci-full-build-not-eval-only-no-self-hosted-runner.md).
- `switch` builds `systemConfigs.default` on the machine itself, requiring
  that machine's own internet — fine on a good link, a real problem on
  wifi/hotspot-only lab machines, and (found 2026-09-08) a machine that has
  to build/fetch a real chunk of closure on-device risks a kernel panic
  outright (`hung_task`/`mmc_rescan`; root cause never found, issue #22
  closed 2026-09-24) regardless of link quality. `prime.sh` (workstation-side) builds the
  closure elsewhere and pushes it over local-network SSH instead, so
  `switch` only ever activates an already-primed closure. **This is
  enforced permanently, not optional**: `switch` and `bootstrap.sh`'s first switch both
  refuse to proceed unless the closure is already primed (escape hatch:
  `FORCE_ON_DEVICE_SWITCH=1`, expect the same panic risk).
  `modules/nix-settings.nix` grants the trust that push needs
  declaratively; `bootstrap.sh` also grants it imperatively right after
  installing Nix, since priming has to work *before* any switch has ever
  activated the declarative version. See
  [ADR-0009](docs/adr/0009-prime-workstation-build-push.md).
- CB1 GPIO header pins (Manta M8P V2.0 expansion connector) are referenced
  by Klipper as `gpiochip<n>/gpio<o>` (`gpiodetect`/`gpioinfo` from
  `libgpiod`, `modules/base.nix`), discovered by hand per board+SoC class,
  not from any published BTT pin table (none exists). Mapping lives in
  [docs/hardware/cb1-gpio-pinout.md](docs/hardware/cb1-gpio-pinout.md). See
  [ADR-0010](docs/adr/0010-cb1-gpio-pins-identified-via-gpiod-not-fixed-numbering.md).

## Commands

- Old evaluating deploy, now `switch-eval` (shell helper, unprimed
  machines only) =
  `sudo -i nix run "github:numtide/system-manager/<rev>" -- switch --flake /opt/cb1-autopipette`
  — `<rev>` is generated from `flake.lock`'s pinned `system-manager` input
  (flake.nix's `system-managerRev`), NOT floating to upstream's latest. An
  unpinned CLI invocation drifts out of sync with the system-manager
  LIBRARY pinned in flake.lock (used to build the config the CLI
  activates) — this bit us 2026-07-30, see
  [docs/incidents/2026-07-30-oom-corruption-kernel-panic.md](docs/incidents/2026-07-30-oom-corruption-kernel-panic.md).
- Helpers (modules/aliases.nix → /etc/profile.d): `switch [store-path]`,
  `switch-eval`, `splash-preview [s]`, `ap-status`, `logs [unit]`, `ap-restart`, `gc`,
  `flash-manta` (reflash the Manta board firmware, see Architecture),
  `flash-octopus` (same for the Octopus V1.1, keyed to printer.cfg's exact
  `[mcu octopus]` serial; unverified on hardware until issue #50 closes),
  `webcam setup|status|off` (deck camera), `local-config setup|status`
- **Deploy = `./prime.sh <host> [ssh-user]` from a WORKSTATION checkout** —
  builds `systemConfigs.default` there, pushes the closure over
  local-network SSH, records the store path + commit on the machine, and
  runs `switch` there: register + activate of that path, detached, no flake
  evaluation on the CB1 (issue #106). `--push-only` to switch later.
  `switch-eval` is the old evaluating switch, for an unprimed machine only. See ADR-0009 (2026-09-08 update: this is enforced by
  tooling now, not just recommended for slow links). Proven on `nick`
  2026-09-08, twice, clean both times. The primed-path `switch` took ~30 s
  on nick (2026-12-03, gen 14) against 12–45 min for `switch-eval`. A
  machine still on a pre-#107 generation needs a one-time bootstrap (README,
  "Updating machines", step 4). `prime.sh` fast-forwards a machine checkout
  that's behind (git bundle over SSH) and asks the machine password once up
  front; `PRIME_PASS=…` in the environment runs it with no TTY (issue #121).
- Format/lint (CI `lint` job enforces it): `nix shell --inputs-from . nixpkgs#nixfmt -c nixfmt $(git ls-files '*.nix')`;
  `statix check .` and `deadnix --fail .` the same way. Config: `statix.toml`.
- Update pins: on a WORKSTATION only — `nix flake update [tricca-src|printer-cfgs|system-manager]`,
  commit flake.lock, PR (main's branch protection requires the `flake-check`
  CI build to pass before any update lands, direct push included — see
  ADR-0008); once merged, `./prime.sh <host>` (syncs the machine's checkout
  and switches it). Never
  edit the lock on a machine.
- Try an app branch on a rig without a rebuild: `tap-branch <branch>` on
  the rig (PYTHONPATH drop-ins in /run, so a reboot or `tap-branch
  --pinned` returns to the pinned build; a branch with new dependencies
  still needs the full pin bump + prime). The kiosk drives it through
  `--list` / `--detach` (transient unit, automatic return to pinned on
  failure, result in /run/tap-branch/last), allowed for `pipette` by
  /etc/sudoers.d/tap-branch (issue #129). See README.
- New machine: flash Armbian minimal (kernel ≥6.x), get network (ethernet
  or wifi), `git pull` this repo to `/opt/cb1-autopipette`,
  `sudo bash bootstrap.sh` (interactive: hostname) — it stops with prime
  instructions if the closure isn't primed yet; from a workstation
  `./prime.sh <host> tricca`, then re-run `bootstrap.sh` to finish. Then
  MCU serial via Mainsail (or via bootstrap.sh's own auto-detect), splash
  eyes-on check, reboot.

## Hard-won rules (violating these cost real debugging days)

1. Nix-generated units have nix-store-only PATH. Call apt binaries by
   ABSOLUTE path (/usr/bin/plymouth, iproute2 via `path = [...]`).
   `command -v` guards fail silently; `|| true` hides it. Worked examples:
   [docs/incidents/nix-store-path-gaps.md](docs/incidents/nix-store-path-gaps.md).
2. If a failing derivation hash didn't change, Nix didn't see the change —
   check git status / flake.lock, not the code.
3. A clean switch ≠ machine matches repo. Grep switch output for WARN
   (skipped etc files are warnings).
4. `sudo nix` fails (secure_path); use `sudo -i nix` with explicit
   `--flake /opt/...` since -i lands in /root.
5. Silent `nix build` = cached success (`--print-out-paths` to confirm).
6. Repo on machines is root-owned; libgit2 refuses cross-user reads —
   operate as root there.
7. /boot (armbianEnv.txt, initramfs) is OUTSIDE system-manager — only
   bootstrap.sh or manual commands touch it. Current settings:
   bootlogo=true, console=serial, extraargs=quiet loglevel=0.
8. Never build heavyweight packages on the CB1 (1 GB RAM). Pure-Python app
   builds on-board in seconds; anything compiled comes from cache or a
   desktop (qemu binfmt) + `nix copy` (needs trusted-users + same lock).
9. Python is 3.14 (nixpkgs-unstable default); pyproject says >=3.12.
   opencv-python is satisfied by nixpkgs opencv4 via pythonRemoveDeps.
10. `environment.etc` always creates a symlink into the Nix store.
    `polkitd` (and possibly other daemons that scan a directory for
    config-like files) silently SKIPS symlinks — no error, it just never
    gets read. If a file placed via `environment.etc` doesn't seem to take
    effect and there's no error anywhere, suspect this first; install it via
    a `preStart` copy (`cp`, not `ln -s`) instead.
11. PolicyKit's `subject.isInGroup()` checks the user ACCOUNT's static
    `/etc/group` membership (NSS), not a process-level systemd
    `SupplementaryGroups=` grant. A service-scoped supplementary group
    (granted to one unit, not the user account) is invisible to
    `isInGroup()` — use the `/proc/<pid>/status`-grep technique instead
    (see Moonraker's own `scripts/set-policykit-rules.sh` for the pattern
    modules/moonraker.nix now follows).
12. `environment.systemPackages` only reaches LOGIN shells: system-manager
    adds `/run/system-manager/sw/bin` to PATH from `/etc/profile.d`, which
    a non-interactive `ssh <rig> <command>` never reads. Anything that must
    work as a one-shot SSH command needs a `/usr/local/bin` link (tmpfiles
    `L+`, as `tap` does in modules/tricca-console.nix). See
    [docs/incidents/nix-store-path-gaps.md](docs/incidents/nix-store-path-gaps.md).
13. system-manager edits `/etc/passwd` even though no module declares a
    user: its NixOS users-groups module declares `root` and `nobody`, and
    userborn rewrites their shell/home/description on EVERY switch,
    existing entries included. Any user shell given as a package also
    lands in the system profile, first on PATH. Give shells as Debian path
    strings (`users.users.root.shell = "/bin/bash"`, modules/base.nix,
    issue #85); `checks.system-shells` enforces it.

## Machine status

Live per-machine snapshots and fleet-wide feature status live in
[`docs/machines/`](docs/machines/) now, not here — check there for current
state (`nick`, `marie`, tapd verification status). Update those files in
place as status changes; incident write-ups and hard-won lessons belong in
[`docs/incidents/`](docs/incidents/) instead.

## Style for this project

Owner: James, Edmonton-based, Linux/Doom Emacs, direct communicator —
expects verification over confidence (check the actual file/device state
before asserting; this repo's history includes several bugs from editing
by memory). Conversation-as-documentation matters: when a debugging session
teaches a rule, the full narrative goes into `docs/incidents/` and a short
evergreen one-liner (if there's an ongoing action for a human to take) goes
into README's Troubleshooting section.

## Agent skills

### Issue tracker

Issues live as GitHub Issues on `Tricca-Technologies-Inc/cb1-autopipette`; use the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default canonical labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`), unmapped. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context — `CONTEXT.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
