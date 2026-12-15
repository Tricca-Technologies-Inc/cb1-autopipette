# Tricca AutoPipette — CB1 machine configuration

Declarative configuration for a BIGTREETECH CB1 (Armbian) driving a Klipper
pipette gantry (Manta M8P V2.0), exposed to non-technical users through a
Chromium kiosk with a Tricca boot splash.

## Architecture

Armbian stays the base OS. On top of it:

| Layer | Owner | Why |
|---|---|---|
| Kernel, bootloader, initramfs, splash theme install | Armbian / apt / bootstrap | board support; /boot is outside system-manager's reach |
| NetworkManager daemon, Xorg, Chromium, plymouth | apt (`bootstrap.sh`) | tight distro coupling; security updates via apt |
| Everything else — netplan, udev, klipper (+ host MCU), moonraker, mainsail, nginx, the AutoPipette app, kiosk, shell helpers | Nix flake via [system-manager](https://github.com/numtide/system-manager) | pinned by `flake.lock`, reproducible, rollbackable |

Pinned inputs: `nixpkgs`, `system-manager`, `tricca-src` (the AutoPipette app
repo) and `printer-cfgs` (the Klipper configs repo). `flake.lock` is the
machine spec; commit it always.

Security override: `pkgs/aiohttp.nix` takes the app's aiohttp to 3.14.5 (with
yarl 1.25.1) on top of the pinned nixpkgs, which ships the vulnerable aiohttp
3.14.3 (issue #59). It exists so we don't have to bump nixpkgs, which would
move the pinned Klipper. Delete it when nixpkgs is next bumped deliberately
past those versions: its asserts fail evaluation once that happens. The flake
check `aiohttp-patched` proves the env tapd and the kiosk run imports the
patched versions.

## Repo layout

```
flake.nix                       inputs + systemConfigs.default
bootstrap.sh                    ALL imperative steps; run once per machine (interactive)
prime.sh                        WORKSTATION-side: build + push a closure to a machine, see below
scripts/write-mcu-serials.sh    bootstrap's [mcu]/[mcu octopus] serial detection; re-runnable
scripts/local-config.sh         the `local-config` helper: local config as a git checkout
scripts/tap-branch.sh           `tap-branch`: run tapd + the kiosk from an app branch, no rebuild
workstation/setup.sh            WORKSTATION-side: one-shot Windows/WSL setup (repos, SSH, VS Code, desktop shortcut)
workstation/open.sh             the desktop shortcut: mount rigs' local config, open the VS Code workspace
tests/                          off-device tests, run as flake checks
.github/workflows/ci.yml        builds systemConfigs.default + packages for real, required on main
modules/base.nix                platform + shared packages
modules/networking.nix          udev rule + netplan replacement (replaceExisting)
modules/klipper.nix             klipper-mcu, klipper
modules/moonraker.nix           moonraker API server + PolicyKit rules
modules/mainsail.nix            nginx: kiosk on :80, Mainsail on :8001
modules/autopipette.nix         FastAPI backend on 127.0.0.1:8000
modules/kiosk.nix               chromium kiosk on tty1; splash handoff
modules/aliases.nix             shell helpers in /etc/profile.d (fleet-wide)
modules/local-config.nix        operator access to tapd's local config (~/.config/tricca-autopipette)
modules/tap-branch.nix          links `tap-branch` into /usr/local/bin; the kiosk's sudo rule for it
modules/schemas.nix             JSON Schemas for hand-edited config at /etc/tricca-autopipette/schemas
modules/nix-settings.nix        trusted-users grant for prime.sh's push (see below)
modules/journal-persist.nix     flushes the journal to SD every minute (armbian-ramlog keeps it in RAM, #101)
pkgs/tricca-autopipette.nix     python package from tricca-src
pkgs/aiohttp.nix                security bump over pinned nixpkgs (#59)
pkgs/mcu-select.nix             flash helpers' board selection (tested by checks.mcu-select)
config/moonraker.conf           nix-managed, read-only
config/klipper-host-mcu.config  Kconfig for the on-board host MCU build
config/klipper-manta-mcu.config Kconfig for the Manta M8P V2.0 (H723) board firmware (ADR-0004)
config/klipper-octopus-mcu.config Kconfig for the Octopus V1.1 (F446) board firmware (ADR-0004)
config/tricca-logo.png          splash watermark source
splash/                         theme installer + splash documentation
docs/adr/                       architecture decision records
docs/incidents/                 past debugging write-ups (see docs/incidents/README.md)
docs/machines/                  live per-machine status (see docs/machines/README.md)
```

Klipper's `printer.cfg` (+ `mainsail.cfg`, `tricca-autopipette.cfg`) seed
ONCE from the pinned `printer-cfgs` input into `/var/lib/moonraker/config/`,
then belong to the machine: SAVE_CONFIG and Mainsail's editor rewrite them
there. Re-seed by deleting the file and restarting klipper.

## Replicating a machine

1. Flash Armbian minimal (kernel >= 6.x) to the CB1; first boot on **ethernet**;
   complete Armbian's firstrun wizard.
2. `sudo git clone <this repo> /opt/cb1-autopipette`
3. `sudo bash /opt/cb1-autopipette/bootstrap.sh` — prompts for hostname, then
   installs apt packages, the `pipette` user, Nix, runs the first switch, and
   installs the splash. Expect the first switch to download closures and
   compile the small host-MCU firmware.
4. Per-machine steps the script prints at the end: wifi via `nmcli` (credentials
   never enter the repo), MCU serial IDs if bootstrap couldn't detect them, reboot.

Boot chain: u-boot → Tricca splash (throbber below logo) → services
(klipper-mcu → klipper → moonraker → autopipette) → kiosk waits for :8000 →
splash retained until Chromium paints. On the lab network the kiosk is at
`http://<host>/` and Mainsail at `http://<host>:8001/` (issue #149), both with no
login.

## Day-2 operations — shell helpers

`tap`, tapd's interactive shell, runs by name from SSH and from every
console, and takes commands on stdin as well as interactively:

```sh
ssh tricca@<rig> tap                               # interactive
printf 'ls system\nquit\n' | ssh tricca@<rig> tap   # scripted
```

It's a real binary from `modules/tricca-console.nix`, not one of the
helpers below, and it's also linked at `/usr/local/bin/tap` so a
non-login `ssh <rig> <command>` finds it.

Defined in `modules/aliases.nix`, landed at `/etc/profile.d/tricca-aliases.sh`
on every machine (log out/in after the first switch to pick them up):

- `switch [store-path]` — activate the build `prime.sh` pushed (issue #106; `prime.sh` normally runs it for you). Detached, no flake evaluation on the machine; rolls back if activation fails
- `switch-eval` — the old switch that evaluates the flake on the CB1; fallback for a machine that wasn't primed (slow: 12-45 min on nick)
- `splash-preview [secs]` — stop kiosk, show the splash, restore the kiosk
- `ap-status` — status of the whole stack
- `logs [unit]` — follow a unit's journal (default: autopipette)
- `ap-restart` — restart klipper/moonraker/autopipette/kiosk after config edits
- `gc` — delete Nix generations older than 30 days (SD-card hygiene)
- `flash-manta` — reflash the Manta M8P V2.0's board firmware from the
  pinned Klipper source (fixes "MCU has deprecated code" drift warnings).
  Verified end-to-end on marie 2026-07-27: requests the bootloader over the
  running Klipper connection, board reboots into the STM32 ROM DFU
  (masked in silicon — a failed/interrupted write can't brick it, just
  re-run), writes via `dfu-util` at the 128KiB-bootloader offset, board
  reboots back into the new firmware automatically. Picks the board by chip
  name (`usb-Klipper_stm32h723xx_*`) and refuses on zero or several
  matches, so an attached Octopus is never selected.
- `flash-octopus` — reflash the Octopus V1.1 (STM32F446, `[mcu octopus]`)
  board firmware the same way, at `0x08008000` (keeps its 32 KiB
  bootloader). Targets the exact `serial:` from printer.cfg's
  `[mcu octopus]` section, never a glob, and refuses if that section,
  serial or device is missing, isn't an F446, or is the same device as
  `[mcu]`. **Not yet verified on hardware** (issue #50) — if the board
  never reaches DFU, use the SD-card fallback under Troubleshooting.
- `webcam setup [device]` / `webcam status` / `webcam off` — set up, check
  and turn off the deck camera stream (see "Deck camera" below)
- `local-config setup [branch]` / `local-config status` — make this
  machine's local config a git checkout of its branch (default: the
  hostname) in the local-config repo (see "Local config" below)
- `tap-branch <branch>` / `tap-branch --pinned` / `tap-branch` — run tapd
  and the kiosk from a Tricca_AutoPipette branch without a rebuild, go back
  to the pinned build, or show which is running (see "Trying an app branch
  on a rig" below). A real command in `/usr/local/bin`, not a shell function,
  so `ssh -t tricca@<rig> tap-branch <branch>` works too
- Both flash helpers refuse if more than one STM32 DFU device (`0483:df11`)
  is present: the M8P and the Octopus share that ID in ROM DFU, so it can't
  tell them apart. `dfu-util` is also installed system-wide for manual
  recovery.

## Operating with plate drawers (axis expansion)

**Not live on any machine yet.** This section describes the machine after
the axis expansion: six plate drawers on a second controller, a BTT Octopus
V1.1 ([ADR-0011](docs/adr/0011-octopus-v1.1-second-usb-mcu-for-plate-drawers.md)),
plus the plunger as axis P. It applies on a machine once all of these are
done:

- the stage-1 Klipper config is pinned (`printer-cfgs` bumped to CFG-1,
  [issue #52](https://github.com/Tricca-Technologies-Inc/cb1-autopipette/issues/52)),
  primed and switched;
- the machine's own config is migrated by hand. A pin bump doesn't reach
  an existing machine's `printer.cfg` (ADR-0005); the migration is in the
  plan's
  [RB1 §3](https://github.com/Tricca-Technologies-Inc/Tricca_AutoPipette/blob/main/docs/plans/axis-expansion/RB1-migration-and-operations.md);
- the drawers and the Octopus are installed and commissioned (issue
  [#57](https://github.com/Tricca-Technologies-Inc/cb1-autopipette/issues/57)
  for nick, [#58](https://github.com/Tricca-Technologies-Inc/cb1-autopipette/issues/58)
  for marie). Each machine's record in `docs/machines/<host>.md` shows
  where it is.

Until then, `G28` and the Home button behave as they do today. The notes
below follow RB1 §4, adjusted by the
[2026-10-26 addendum](https://github.com/Tricca-Technologies-Inc/Tricca_AutoPipette/blob/main/docs/plans/axis-expansion/ADDENDUM-2026-10-26.md)
(no EBB42 toolboard, no CAN; tip-safe stops per plate).

**Homing.** Bare `G28`, the kiosk's Home button and `tap`'s `init` /
`home all` all home Z, X, Y, park the gantry, then **pull all six drawers
in** and **home the plunger**.
- Keep hands clear of the drawer openings while homing.
- The plunger homes after the gantry parks (X150 Y150, tip fully raised),
  so any liquid left in the tip is pushed out there. Keep that spot clear
  of open labware, or put a waste tray there.
- `G28` takes only the letters X Y Z U V W A B C P, separated by spaces
  (`G28 U V`). Anything else (`G28 E`, `G28 XY`) is refused instead of
  homing everything.
- If homing fails, Klipper switches the motors off and everything counts
  as unhomed. Fix the cause and home again.

**Refused moves.** Klipper checks every move against a collision
interlock. A refused move doesn't move anything, and its error starts with
`Move refused by interlock:` followed by the reason.
- Drawers only move on a plate command or during homing. A plate command
  is refused if the gantry isn't homed, the tip is below the safe height
  (`z_safe`), or that plate isn't homed.
- The tip won't lower unless every drawer is homed and sitting at one of
  its tip-safe stops (by default fully in or fully out). Move the drawer to
  a stop first.
- After motors are switched off (`M84`, idle timeout, or a stepper
  disabled by hand), the drawers and plunger count as unhomed, even once a
  motor is back on. Home again.
- If a drawer is moved while a run is paused and the tip would come down
  onto it, Resume is refused and the run stays paused. Put the drawer back
  at a tip-safe stop and resume again.
- Mainsail's Z-offset buttons move the tip too, and are refused under the
  same rules.
- `MANUAL_PROBE` and `Z_ENDSTOP_CALIBRATE` are disabled.
- **Never type** `G1.1`, `G0.1`, any command ending in `_BASE`,
  `M84.1`/`M18.1`, anything with `_PLATE_INTERNAL`, or `SET_GCODE_VARIABLE`
  on `_PLATE_CFG`, `_PLATE_STATE`, `_PIPETTE_CFG`, `_PIPETTE_STATE` or
  `_GSTATE`. These are Klipper's unchecked originals and bypass the
  interlock.

**E-stop recovery.** The E-stop cuts all power: the CB1, the M8P, the
Octopus and the servo.
1. Before resetting the E-stop, clear the hazard: nothing (hands,
   labware) in a drawer's path or under the gantry.
2. Reset the E-stop and wait for the kiosk to come back. Everything is now
   unhomed, and any running protocol has ended. If Klipper reports an MCU
   error (a board came up after Klipper did), send `FIRMWARE_RESTART` from
   the Mainsail console.
3. Note where the protocol stopped (run status, or `tap` history) before
   anything else.
4. Tip check. If a tip is on and holds liquid you care about, take it off
   by hand now; homing pushes the liquid out at the park position. Then
   reconcile the tip inventory with `tips` / `set_tips`, since tapd's saved
   state is from before the stop.
5. Home (above). The drawers retract and the plunger homes.
6. Check that all plates show homed and in: `QUERY_PLATES` in the Mainsail
   console, or `tap`'s `plates` command once tapd's drawer commands land
   (TAP-4).
7. Restart the protocol from a safe step, or start it again.

Drill this once per machine during commissioning (test M-18).

## Deck camera

A USB UVC webcam with MJPEG output, fixed above the deck (issue #81; the CB1
has no Pi camera port). `modules/webcam.nix` runs ustreamer on
`127.0.0.1:8080`, passing the camera's MJPEG through without re-encoding,
and the rig's nginx serves it at `http://<host>/webcam/?action=stream`
(snapshot: `?action=snapshot`). The `webcam` helper registers it with
Moonraker as `deck`, so Mainsail shows it and the kiosk Run tab finds it
through `server.webcams.list`.

Per-rig settings live in `/etc/tricca-webcam.env`, which is machine-owned
and never in the repo: the camera's `/dev/v4l/by-id/...` path carries its
serial. A machine without that file has no camera, and the `webcam` unit is
skipped at boot.

```
DEVICE=/dev/v4l/by-id/usb-<camera>-video-index0
RESOLUTION=1280x720
FPS=15
V4L2_CTRLS=            # e.g. focus_automatic_continuous=0,focus_absolute=30
```

Bring-up (`bootstrap.sh` runs `webcam setup` itself when a camera is plugged
in):

1. Plug the camera in and run `webcam setup`. It picks the one camera in
   `/dev/v4l/by-id` (name it, `webcam setup /dev/v4l/by-id/...`, if there
   are several), checks it offers MJPEG at the configured size, writes the
   settings file, starts the stream and registers it with Moonraker.
2. If it says the camera has no MJPEG mode at that size, it lists the sizes
   it has: set `RESOLUTION` to one in the settings file and re-run
   `webcam setup`.
3. Open `http://<host>/webcam/?action=stream` from a laptop and check the
   framing.
4. If the image is soft, `webcam status` lists the camera's controls. Put
   the ones you want in `V4L2_CTRLS` (comma-separated `name=value`) and
   re-run `webcam setup`; they're applied each time the stream starts.

`webcam setup` keeps `RESOLUTION`, `FPS` and `V4L2_CTRLS` from an existing
settings file, so re-running it after swapping the camera only changes
`DEVICE`. `webcam off` stops the stream and removes the settings file and the
Moonraker entry. The stream has no authentication, like the kiosk and Mainsail.

## Remote access (tailnet)

Operators and developers reach a rig's kiosk and Mainsail from a laptop or
phone over a Tailscale tailnet owned by the Tricca-Technologies-Inc GitHub
organisation (issue #145, [ADR-0012](docs/adr/0012-tailscale-from-nix-serve-only-ingress.md)).
Nothing on the rig binds a new address: `tailscale-serve.service` maps

| Address | Goes to |
|---|---|
| `https://<host>.<tailnet>.ts.net/` | the kiosk (`127.0.0.1:8000`) |
| `https://<host>.<tailnet>.ts.net/webcam/?action=stream` | the deck camera (`127.0.0.1:8080`) |
| `https://<host>.<tailnet>.ts.net:8443/` | Mainsail (`127.0.0.1:8001`) |

Who may reach which port is set by the tailnet policy, kept reviewed in
[`docs/tailnet-policy.hujson`](docs/tailnet-policy.hujson): operators and
developers get `:443` and `:8443`, developers also get SSH. A device on the
tailnet that isn't in either group can't reach a rig at all. The LAN is
unchanged: the kiosk on `http://<host>/` and Mainsail on `http://<host>:8001/` still work with no login.

One-time tailnet setup (an admin, in the Tailscale admin console):

1. Sign in with GitHub and create the tailnet for the organisation.
2. DNS: turn on MagicDNS and HTTPS Certificates.
3. Access controls: paste `docs/tailnet-policy.hujson`, with the GitHub
   logins filled in (`<login>@github`).

Per rig, once, at the rig (after a `switch` that includes `modules/tailscale.nix`):

1. `sudo tailscale up --advertise-tags=tag:rig --accept-dns=false`
2. Open the printed link on any device and sign in with a GitHub account in
   `group:developers`.
3. `sudo systemctl restart tailscale-serve`, then `systemctl status tailscale-serve`
   lists the three mappings. The first HTTPS request can take a few seconds
   while the certificate is issued.

`tailscale status` shows the rig's tailnet name and address. The node key in
`/var/lib/tailscale` is per-rig state; `sudo tailscale logout` removes the rig
from the tailnet.

## Workstation setup (Windows + WSL)

For changing the code, configs, protocols and locations from one VS Code
window on a Windows workstation (e.g. Yeti). In WSL, from a checkout of
this repo:

```sh
~/cb1-autopipette/workstation/setup.sh               # rig: nick=192.168.0.111
~/cb1-autopipette/workstation/setup.sh nick=192.168.0.111 marie=10.0.0.16
```

It installs and configures everything (gh, the three repos in `~`,
Tricca_AutoPipette's `uv` environment and git hooks, SSH keys to the rigs,
VS Code and its WSL extension) and puts an **AutoPipette** shortcut on the
Windows desktop. The shortcut (`workstation/open.sh`) mounts each rig's
local config at `~/rigs/<rig>` over SSH (sshfs) and the rig's config
schemas at `/etc/tricca-autopipette/schemas`, then opens
`~/autopipette.code-workspace`: **TAP code** (`~/Tricca_AutoPipette`) and
**<rig> config** in one explorer, both editable.

- Code changes go through a branch and PR as usual, then reach the rigs by
  a `tricca-src` bump and a prime from the same workstation.
- A rig's config and protocols are its local-config checkout; Source
  Control commits push to the rig's branch with your gh login, and the
  folder's tasks (Check this protocol, Apply config changes, Show tapd log,
  Open kiosk) run on the rig over SSH. Connections to each rig are shared
  (`ControlMaster`, kept 10 min), so only the first task pays the SSH
  handshake. Most of Check this protocol's wait is `tap` starting on the
  CB1 (about 12 s, Tricca_AutoPipette#327).
- A rig that's off is skipped; open the shortcut again once it's back.
  Re-running `setup.sh` is safe.

## Updating machines after an app change

The app itself (`tricca_autopipette` / `autopipette_kiosk`) lives in the
separate `Tricca_AutoPipette` repo, pinned here as the `tricca-src` flake
input. A change there doesn't reach any machine until its pin is bumped and
that's switched in:

1. **On a workstation**, in this repo: `nix flake update tricca-src`
   (or plain `nix flake update` to pick up everything). Commit
   `flake.lock`, push, PR, merge to `main` — branch protection requires the
   CI build (`.github/workflows/ci.yml`) to pass first.
2. **The machine's checkout** has to be on the same commit as the
   workstation's. `prime.sh` does this itself (issue #121): if
   `/opt/cb1-autopipette` is behind, it fast-forwards it over the same SSH
   link (a git bundle, so the machine needn't reach GitHub). It refuses if
   the machine is ahead, has diverged, or has uncommitted changes to
   tracked files. A `git pull` there changes nothing by itself — see
   CONTEXT.md's **Switch** entry.
3. **Prime, always** — `switch` refuses to build or fetch on-device
   by itself (see below for why) and will just print these same steps back
   at you if you skip this. From the same workstation checkout, same
   network as the machine (wifi or hotspot both work, doesn't need to be
   ethernet — just the same local network, not routed over the internet):
   ```
   ./prime.sh <machine-hostname-or-ip>
   ```
   Builds `systemConfigs.default` locally, pushes the closure straight
   into the machine's Nix store over SSH, records the pushed store path and
   commit on the machine (`/var/lib/tricca-switch/primed`), then runs
   `switch` there and follows its log to the health-check result
   (`--push-only` stops after recording, for a `switch` later).

   It asks for the machine's password once, up front, and only when
   something needs it: SSH login without a key, or sudo. For an unattended
   run, put it in the environment instead (`PRIME_PASS=… ./prime.sh
   <machine>`); never on the command line. With key auth
   (`ssh-copy-id tricca@<machine>`, recommended) the password is only for
   sudo. Without a key, `sshpass` (if installed) answers the SSH logins;
   otherwise ssh asks for the password on each connection and the push
   shows no progress line. See
   [ADR-0009](docs/adr/0009-prime-workstation-build-push.md) and
   CONTEXT.md's **Prime** entry.

   One-time workstation setup `prime.sh` needs and checks for itself:
   ```
   sudo apt-get install -y qemu-user-static binfmt-support
   echo 'extra-platforms = aarch64-linux' | sudo tee -a /etc/nix/nix.custom.conf
   sudo systemctl restart nix-daemon
   ```
   The machine side of the trust needed for the push (`nix.settings.trusted-users`
   for the `tricca` account) is set imperatively by `bootstrap.sh` on every
   machine now — nothing to set up by hand, unless priming a machine
   bootstrapped before 2026-09-08 (see `prime.sh`'s own error message if so).
4. **That's the switch** (`prime.sh` ran it). `switch` registers and
   activates the recorded store path, with no flake evaluation on the CB1,
   detached in the `tricca-switch` unit so a dropped SSH session can't cut
   it between register and activate. It refuses if `/opt/cb1-autopipette`
   isn't on the commit the build came from (re-prime), and if activation
   fails it re-activates the previous generation. Run `switch` on the
   machine yourself after `prime.sh --push-only`. Logs persist in
   `/var/lib/tricca-switch/` (`/var/log` is RAM-backed, #101). On nick,
   the whole switch takes about 30 s (2026-12-03), against 12–45 min for
   `switch-eval`. No TTY is needed: sudo gets the password on stdin, so
   `PRIME_PASS=… ./prime.sh <machine>` works from a script or an agent.

   **First deploy to a machine still on a generation from before #107**
   (`switch` there is still the old evaluating one, so plain `prime.sh`
   would run a full 12–45 min flake eval on the CB1): bootstrap it once
   with the new build's own switch script.
   ```
   ./prime.sh --push-only <machine>            # push + record the build
   # find the new build's switch script (store path printed by prime.sh):
   nix-store -qR /nix/store/<…>-system-manager | grep -- '-tricca-switch$'
   # on the machine:
   sudo systemd-run --unit=tricca-switch --collect /nix/store/<…>-tricca-switch \
     /var/lib/tricca-switch/switch-$(date +%Y%m%dT%H%M%S).log
   sudo tail -f /var/lib/tricca-switch/switch-*.log   # ends with RESULT: ok
   ```
   If `--push-only` couldn't record the build, write
   `/var/lib/tricca-switch/primed` by hand: two lines, `path=<store path>`
   and `commit=<full commit hash>`. After this one time, plain
   `./prime.sh <machine>` works.

`switch` (and `bootstrap.sh`'s own first-switch step) actively **refuse**
to proceed if the closure isn't already primed, rather than silently
building/fetching on-device — an on-device build/fetch of this size has
repeatedly panicked a CB1's kernel under real write load, even on healthy
hardware (see
[docs/incidents/2026-09-08-card-swap-ethernet-fix-recurring-mmc-panic.md](docs/incidents/2026-09-08-card-swap-ethernet-fix-recurring-mmc-panic.md)
and issue #22, closed 2026-09-24 without a root cause — priming is the
permanent answer, not a stopgap). The evaluating switch survives as `switch-eval`,
with a genuine-emergency-only bypass,
`FORCE_ON_DEVICE_SWITCH=1 switch-eval`, that does exactly what `switch` used to
do unconditionally — expect it to risk the same panic.

### Trying an app branch on a rig

To try a Tricca_AutoPipette branch on a rig before it merges, without the
bump, build and prime above (issue #123):

```sh
tap-branch feat/my-change   # fetch origin/feat/my-change into /opt/tap-dev, run it
tap-branch                  # which build is running, and the services' state
tap-branch --pinned         # back to the build flake.lock pins
tap-branch --list           # the source repository's branches, name and hash
```

The branch's `src/` goes ahead of the installed package through
`PYTHONPATH`, set by drop-ins for `tapd` and `autopipette` under
`/run/systemd/system`, so a reboot also returns to the pinned build. tapd,
the kiosk backend and the kiosk restart; the kiosk's start clears Chromium's
cache, so the branch's pages show.

- It refuses while Moonraker reports a job `printing` or `paused`, and when
  it can't read the job state (`--force` skips that check).
- If a service fails to start it prints the journal and points to
  `tap-branch --pinned`.
- It reuses the installed Python env: a branch that adds a dependency won't
  start. That still needs the full path above: a `tricca-src` bump, a
  build and a prime.
- The `tap` shell stays on the pinned code; for the branch there too, run
  `PYTHONPATH=/opt/tap-dev/src tap`.
- Klipper's config and printer-cfgs are untouched; only the Python app
  changes.
- The drop-ins also set `TAP_BRANCH` and `TAP_BRANCH_REV`. tapd always has
  `TAP_BUILD_REV`, the pinned commit. Together they let the app show what
  it runs.

**From the kiosk (issue #129).** The kiosk's Settings branch switch
(Tricca_AutoPipette#329) uses `tap-branch --detach <branch>` and
`tap-branch --pinned --detach`. These run the switch as a transient unit,
`tap-branch.service`, because the switch restarts the kiosk's own backend.
- The name and job checks still answer the caller straight away.
- If a detached branch fails to start, it goes back to the pinned build by
  itself.
- Each detached run writes its outcome as JSON to `/run/tap-branch/last`
  (`target`, `rev`, `ok`, `reverted`, `message`, `log`). The unit's full
  output is in `journalctl -u tap-branch`.
- `/etc/sudoers.d/tap-branch` lets the `pipette` user run only `--list`
  and these two `--detach` forms, without a password.

Moonraker's update_manager is intentionally absent — this pull+prime+switch
flow is the only update path, deliberately.

## apt vs Nix, and kernel updates

The Nix half is pinned; the apt half (kernel, NM, Xorg, Chromium, plymouth,
the onboard on-screen keyboard) follows Debian/Armbian. A rig bootstrapped
before onboard was added gets it with
`sudo apt-get install -y onboard at-spi2-core dconf-gsettings-backend libglib2.0-bin gir1.2-atspi-2.0 dbus-bin`, then
`sudo systemctl restart kiosk`. Kernel updates are taken deliberately for security
but treated as maintenance events: run them, reboot promptly, and verify
wifi (`nmcli device status` — the rtl8189fs driver is the likely casualty),
the stack (`ap-status`), and the kiosk. The previous kernel remains bootable
from u-boot if a regression bites.

## Local config

Each machine's own tapd config (system profiles, deck and drawer
locations, its own protocols) lives in tapd's local config root,
`/var/lib/autopipette/.config/tricca-autopipette`, and is linked at
`~/.config/tricca-autopipette` for `tricca`
(`modules/local-config.nix`). `tricca` is in the `pipette` group, the tree
is group-writable, and tapd writes with `UMask=0002`, so files edited by
hand or by tapd (kiosk Settings, `save_locations`) stay editable by both.
Log out and back in after the first switch for the group to apply.

```
~/.config/tricca-autopipette/
├── system/      # default_system.json, active.json -> the active profile
├── locations/   # deck and drawer stops
└── protocols/   # this machine's protocols (override the shared ones)
```

The shared defaults under `/var/lib/autopipette/config` and
`/var/lib/autopipette/protocols` are seeded from Tricca_AutoPipette on first
boot; change a machine by adding a same-named file to the local root, not
by editing those.

The local root is tracked in the private
`Tricca-Technologies-Inc/tricca-autopipette-local-config` repo, one branch
per machine. Once per machine, as `tricca`:

```sh
local-config setup        # makes ~/.ssh/tricca-local-config, prints a gh command
# on a workstation with write access to the repo, run the printed
#   gh repo deploy-key add - --allow-write ...
local-config setup        # again: checks out the branch over the existing files
```

Editing in VS Code over Remote-SSH: the local-config repo ships
`.vscode/` and `START HERE.md`. Its settings point at the JSON Schemas in
`/etc/tricca-autopipette/schemas/` (`modules/schemas.nix`), generated at
build time from the pinned Tricca_AutoPipette's `scripts/export_schemas.py`,
so a wrong key or value in a config file is underlined.

The deploy key reaches only that repo. `setup` never overwrites existing
files: anything that differs from the branch shows in `git status`. A
machine with no branch yet starts one from `main`. After that it's plain
git in `~/.config/tricca-autopipette` (commit, `git push`, `git pull`), then
restart tapd (`sudo systemctl restart tapd`) for it to re-read the files.

## Per-machine state (never in the repo)

hostname · wifi credentials (NetworkManager) · MCU serial IDs (M8P, Octopus) ·
deck camera settings (`/etc/tricca-webcam.env`) · the local-config deploy key (`~tricca/.ssh/tricca-local-config`) ·
SAVE_CONFIG calibration values · the tailnet node key (`/var/lib/tailscale`) · TLS identities if added.
Everything else must come from this repo — if a machine works and the repo
doesn't say why, that's a bug in the repo.

## Troubleshooting

Short, evergreen gotchas — things worth knowing before you go debug from
scratch. Past incidents (root-cause forensics, dates, commit-by-commit
walkthroughs) live in [`docs/incidents/`](docs/incidents/) instead; check
there for the full story behind any of these, or if a new issue doesn't
match anything below.

- **If the failing drv hash didn't change, Nix didn't see your change.**
  Check `git status` — with a git-based flake, uncommitted/unpulled state
  (including `flake.lock`) is the usual cause.
- **A clean switch means "applied what it owns", not "machine matches repo".**
  Grep switch output for `WARN` — a skipped etc file is a warning, not an error.
- **`switch` runs itself detached** (the `tricca-switch` unit, issue #106);
  `switch-eval` doesn't, so run that where a dropped connection can't kill it
  (a real terminal, `tmux`, or `systemd-run`). One killed between registering and activating
  leaves the profile on the new generation while `/etc` and the services stay
  on the old one, and everything still reports `active`. To fix it, run
  `sudo systemd-run --collect /nix/var/nix/profiles/system-manager-profiles/system-manager/bin/activate`.
  See [the 2026-12-01 incident](docs/incidents/2026-12-01-nick-switch-cut-off-mid-activation.md).
- **Wifi set up in Armbian's first-boot wizard disappears at the first
  reboot after bootstrap.** The switch replaces the netplan file that held
  it. Always run bootstrap's closing `nmcli device wifi connect` step, even
  if wifi is working at that moment. See
  [docs/incidents/2026-09-23-marie-reinstall.md](docs/incidents/2026-09-23-marie-reinstall.md).
- **Many `Unmanaged path already exists` WARNs for our own /etc files
  mean an earlier switch failed partway**, so system-manager never
  recorded them and will keep skipping them. Save each link's target,
  remove the links, switch again. Same incident doc for the exact steps.
- **`sudo nix` fails; `sudo -i nix` works** (secure_path strips the Nix profile).
  The `switch` helper does this for you.
- **`nix build` printing nothing means cached success**, not a hang:
  `--print-out-paths` to confirm.
- **Nix builds from a root-owned `/opt` repo require root** (libgit2 ownership
  check); keep the repo root-owned and use the helpers.
- **`switch` refusing with "Nothing primed" or "re-prime"**, or
  `switch-eval`/`bootstrap.sh` refusing with "Not primed yet", is
  working as intended, not an error — run `./prime.sh <host>` from a
  workstation first. See "Updating machines after an app change" above.
- **`warning: unknown setting 'eval-cores'/'lazy-trees'`** — harmless
  Determinate-Nix settings read by upstream Nix components.
- **`mcu 'mcu': Unable to connect` at Klipper startup means a serial-ID
  mismatch, not a wiring/permissions problem.** The Manta's USB serial ID is
  unique per physical board, so it can never live in the shared
  `tricca-autopipette.cfg` macros file — `bootstrap.sh` auto-detects it from
  `/dev/serial/by-id/usb-Klipper_stm32h723xx_*` and writes it into printer.cfg
  (machine-owned) instead; the Octopus V1.1 (`usb-Klipper_stm32f446xx_*`)
  goes in `[mcu octopus]` the same way. Check `dmesg | grep -i acm` and
  `/dev/serial/by-id/` against printer.cfg's `[mcu]` / `[mcu octopus]`
  sections if this recurs. `sudo bash /opt/cb1-autopipette/scripts/write-mcu-serials.sh`
  adds any missing section on its own; it never changes an existing one.
- **A board left in STM32 DFU mode (after an interrupted/failed
  `flash-manta` or `flash-octopus`), or a board you need to force into DFU:**
  stop klipper (`sudo systemctl stop klipper`), then on the board hold
  BOOT, tap RESET, release BOOT. `sudo dfu-util -l` must show exactly ONE
  `[0483:df11]` device (one `path=` value; each device prints several
  `alt=` lines). Both boards use that same ID in DFU, so if two show up,
  RESET the one you're not flashing (without BOOT) first. Write
  the current generation's image at that board's application offset —
  the wrong offset overwrites its bootloader:
  ```
  # Octopus V1.1 (F446, 32 KiB bootloader)
  sudo dfu-util -d 0483:df11 -a 0 -s 0x08008000:leave -D <octopusFirmware>/klipper.bin
  # Manta M8P V2.0 (H723, 128 KiB bootloader)
  sudo dfu-util -d 0483:df11 -a 0 -s 0x08020000:leave -D <mantaFirmware>/klipper.bin
  ```
  Find the store paths with `grep -o '/nix/store/[^"]*klipper-firmware-[^/]*' /etc/profile.d/tricca-aliases.sh`.
  dfu-util may report `Error during download get_status` after
  `File downloaded successfully` — that's the `:leave` reset, not a
  failure. Then `sudo systemctl start klipper`. The ROM bootloader is in
  silicon; a bad write can't brick the board, just retry.
- **Octopus SD-card fallback** (if DFU doesn't work for it): copy the
  image to a FAT-formatted microSD card as `firmware.bin`
  (`cp <octopusFirmware>/klipper.bin /media/.../firmware.bin`), insert it
  in the Octopus, power-cycle the board. Its BTT bootloader flashes it and
  renames the file to `FIRMWARE.CUR` once taken. Before overwriting, save
  any existing `firmware.bin` / `FIRMWARE.CUR` from the card — that's the
  previous firmware to roll back to.
- **After `switch`, Klipper stuck `shutdown` with "Lost communication with
  MCU 'CB1'"** means the restart of `klipper-mcu.service` raced klippy's
  live connection to it. This cascades into a real MCU shutdown too (the
  Manta board), which `systemctl restart klipper` does **not** clear —
  send `FIRMWARE_RESTART` instead (`curl -X POST
  127.0.0.1:7125/printer/firmware_restart`, or from `tap`/Mainsail's
  console). Full forensics:
  [2026-09-24 incident](docs/incidents/2026-09-24-marie-switch-mcu-shutdown-cascade.md).
- **`Error during activation: EOF while parsing a value at line 1 column 0`
  while "Reading etc file definitions" means a 0-byte manifest** (an
  interrupted build left a corrupt output), not a config error. Fix:
  `nix build .#systemConfigs.default --repair -o <path>`, then `switch`
  again. Full forensics:
  [2026-07-30 incident](docs/incidents/2026-07-30-oom-corruption-kernel-panic.md).
- **`switch` always needs `--accept-flake-config`** (the `switch` helper and
  `bootstrap.sh` already pass it) — without it, Nix rejects
  system-manager's own binary-cache substituter and silently compiles its
  Rust CLI from source on-device instead, which has caused both an OOM-kill
  and a kernel panic on a 1GB-RAM machine. Also pins the CLI to the exact
  rev in `flake.lock` (`system-managerRev` in `flake.nix`), not upstream's
  latest, so it can't drift out of sync with the pinned system-manager
  *library* used to build the config it activates. Full story:
  [2026-07-30 incident](docs/incidents/2026-07-30-oom-corruption-kernel-panic.md).
- **On a slow/lossy link (mobile hotspot, weak wifi), also add `--max-jobs 1
  --cores 1 --http-connections 2`** (also already in the `switch` helper).
  Nix's default `http-connections = 25` opens up to 25 simultaneous
  downloads — fine on real wifi, but on a bad link it causes many files to
  fail at once and cascades into `Cannot build '<drv>'. Reason: 1 dependency
  failed.` A stalled-looking log (no new "copying path" line for minutes) is
  not necessarily hung — Nix only prints on a download's *error* or
  *completion*. Check `ps -o stat,wchan` on the switch process before
  assuming a hang: `S` (interruptible sleep) with no D-state processes means
  it's waiting on network I/O, not actually stuck.
- **PATH gaps in Nix units aren't only apt tools — our own scripts hit them
  too.** Nix-generated systemd units get a nix-store-only `PATH`; any call
  to a binary by bare name (not an absolute path or a declared `path =
  [...]`) is at risk, and fails with no error anywhere. Worked examples:
  [nix-store-path-gaps.md](docs/incidents/nix-store-path-gaps.md).
  Verifying a fix on an already-running service needs an explicit
  `systemctl restart <unit>` — a plain `switch` reloads the unit file but
  doesn't restart what's already running.
- **A burst of klippy "Resetting prediction variance" clock resyncs on
  `klipper-mcu.service` is not a motion-timing issue.** That unit is the
  host-emulated `CB1` MCU (no real oscillator) — not the physical Manta
  board — so resyncs there carry no motion-timing risk. On a 1GB-RAM box,
  swap pressure is the likely trigger; check swap usage before chasing it
  as a hardware problem.
- **A large `switch` (e.g. a multi-week jump on `nick`) can wedge the whole
  machine, not just the build** — this is an active, only-partially-solved
  problem specific to low-RAM/SD-card machines, not a quick gotcha. See
  [nick's generation-8 upgrade history](docs/incidents/nick-generation-8-upgrade.md)
  for the full mitigation stack (dirty-page tuning, stopping the kiosk
  first, throttled builds) before attempting one.
