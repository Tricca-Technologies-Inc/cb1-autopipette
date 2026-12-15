# nick

## Status (2026-12-15)

- **Address: 192.168.0.110** on `TP-Link_B2B8` (DHCP moved it back from .111; still not reserved).
- **Deployed 2026-12-15 16:10:** cb1 `583f29c` (tricca-src `f836be5`, printer-cfgs `70cc657`), `RESULT: ok`. It brings in Tricca_AutoPipette #387 (`plate_shake` on the Commands page) and #390 (#388, the `plate_raise` safety).
- **Klipper edits** (Moonraker file API, then `FIRMWARE_RESTART`, Klipper `ready`):
  - `plate-macros.cfg`: Configs #23 (PLATE_SHAKE's range refusal names PLATE_SHAKE) and #24 (`_SAFETY.plate_z_check`). Backup `plate-macros.cfg.bak-20261215-plate-z`.
  - `tricca-autopipette.cfg`: `[fan_generic fan]` `shutdown_speed: 1.0`, so the fan runs at full speed after every STOP or shutdown, even if it was off. Klipper can't keep the fan's previous state through a shutdown; the owner chose this for now. Backup `tricca-autopipette.cfg.bak-20261215-fan`.
- **Verified without motion:** `TAP_BUILD_REV=f836be5`; `plate_raise` is available; turning it off sets Klipper's `plate_z_check` to False and lists it in `safeties_off`, and turning it on clears it; the Commands page accepts `plate_shake` and refuses it only for "Z not homed".
- **Owed (motion, on hold until the owner clears the deck):** with `plate_raise` off and the tip at about Z20, a plate jog and `home plate1` run without raising Z; back on, a plate jog raises the tip first; a short `plate_shake` from the Commands page.
- The restarts put every runtime safety back on (`descent_check`, `drawer_check` and `xy_travel_height` had been off). Turn them off again only when the owner asks.
- Earlier on 2026-12-15 the owner fixed plate3's homing switch ("No trigger on manual_stepper plate3 after full movement"); Home all then completed with all six plates and the plunger homed.

## Status (2026-12-14)

- **Stage 2 entered 2026-12-14** on cb1 `11f9ce5` (tricca-src `3345633`); no deploy needed, since tapd follows Klipper's `_PIPETTE_CFG.stage` (#54).
  - Lead check first: home the plunger, then `MANUAL_STEPPER ... MOVE=-4` moved 4.0 mm on the calipers, so `rotation_distance: 8` (1:1) is right and `max_travel: 68` stands.
  - That made the active `p100_vertical` curve wrong: it asked 2.43 mm/µL (194 mm for 72 µL; 25 µL already past the 68 mm stroke), likely ported data from a 2 mm-lead rig. The owner replaced it with a placeholder straight line, 0–110 µL over 0–68 mm (0.618 mm/µL), written with `tap set_config`, which put it in the local root's `pipettes/p100_vertical.json` (`/var/lib/autopipette/.config/tricca-autopipette/`; not yet committed to the `nick` branch). A gravimetric calibration replaces it. No liquid file carries its own curve.
  - Edits (Moonraker file API), then `FIRMWARE_RESTART`: `plate-macros.cfg` `variable_stage: 2`; `tricca-autopipette.cfg` `[manual_stepper pipette_stepper]` `position_min: -68`, `position_max: 0`. Backups: `plate-macros.cfg.bak-20261214-stage2`, `tricca-autopipette.cfg.bak-20261214-stage2`.
  - Verified: tapd `ls system` shows "P, stage 2, -68 to 0 mm"; an unhomed `G1 P-1` is refused ("Move refused by interlock: plunger not homed"); after Home all, M-21 `G1 P-70` is refused ("Move out of range") with nothing moving.
  - The first Home all failed with "Endstop z3 still triggered after retract"; the owner fixed the z3 switch and the second completed.
  - Still owed: M-20 (gravimetric, with the new calibration) and the check that an aspirate emits absolute `G1 P` moves.
  - Rollback: restore the two backups and `FIRMWARE_RESTART`. Never switch nick to a generation older than #78 (tricca-src `713d730` or earlier).
- **Kiosk cost measured 2026-12-14 (TAP #294, closed):** Chromium about 20% of one core (of 4) idle or during a run, camera live; the board stays 80–92% idle during a run. Memory is fine without VS Code: about 400 MB available. A VS Code Remote-SSH server left on nick held 120–160 MB and filled swap, and it keeps running after the window closes: stop it (`pkill -u tricca -f '[.]vscode-server'`) when done. Load-test protocol: `protocols/tests/kiosk_load_test.pipette` in the local root (no tip or liquid, Z0, jogs plus each drawer to `covered` and back).

## Status (2026-12-08)

- **Deployed 2026-12-08 11:35:** cb1 `9e93fac` (tricca-src `3bb5e8b`), generation 21, store path `bl9labl9xy1xdkns7z8fpiav4bfwr14m-system-manager`, `RESULT: ok`. Primed from the owner's terminal. It brings in Tricca_AutoPipette#331 (#329, the Settings branch switch) and #332 (#330, developer mode).
- **#329 and #330 verified on the panel** by the owner:
  - Seven taps on the build line turned developer mode on, with the countdown in the notice line. The mode was still on after a power-cycle and after each branch switch (`/var/lib/autopipette/developer_mode`).
  - Switching to `dev/developer-mode-check`, a branch at `main`, worked (`ok: true`). The magenta bar and Back to pinned showed, also with developer mode off, and Back to pinned returned to `pinned 3bb5e8b`.
  - Switching to `dev/tap-branch-demo` also worked. That branch predated the branch switch, so its page had no Back to pinned, and nick had to be restarted to leave it. Both test branches have since been deleted.
  - Bug found: a tap on the "Developer mode" row text turned the mode off (Tricca_AutoPipette#333, open).
  - A kiosk tab opened through a VS Code port forward stays blank after a switch restarts the backend. Re-adding port 8000 in VS Code's Ports panel brings it back; nick's own screen is unaffected.

## Status (2026-12-07)

- **Deployed 2026-12-07 14:38:** cb1 `e4bf071` (tricca-src `3985116`), generation 20, store path `6bgqd4m9nxcn076a29gi5nmmq1p80a6p-system-manager`, `RESULT: ok`. It brings in #130: the kiosk-facing `tap-branch` forms and their sudo rule.
- **#129 verified on hardware.** The test script ran each call as `pipette` in a transient unit, with tapd's Nix-only PATH, the way the app will run it.
  - `sudo -l -U pipette` lists exactly the three allowed forms. `--list` works with no password and printed 20 branches.
  - `--force`, a bare `--pinned`, and `--force` after `--detach` are all refused by sudo.
  - `--detach dev/tap-branch-demo` switched (`ok: true`). tapd then had `TAP_BRANCH` and `TAP_BRANCH_REV` set, next to `TAP_BUILD_REV=3985116`.
  - `--detach dev/no-such-branch` wrote `ok: false` and left the branch running.
  - `--pinned --detach` returned to the pinned build (`ok: true`), with all three services `active`.
  - Not tried on hardware: the automatic return to pinned after a branch fails to start. The off-device tests cover it.
  - tapd's PATH has only Nix store paths. The app must call `/usr/bin/sudo -n /usr/local/bin/tap-branch` by absolute path (Tricca_AutoPipette#329).
- **Deployed 2026-12-07 12:02:** cb1 `ad23da0` (tricca-src `3985116`), generation 19, store path `891yslnw02nax1f0m8rwp688qzia7bw9-system-manager`, `RESULT: ok`. This was the first run of the new `prime.sh` (#122), from the owner's terminal. It brings in #118, #124 (`tap-branch`), #127 (journal flush) and the docs PRs.
- **`tap-branch` verified on hardware (#123):**
  - `tap-branch dev/tap-branch-demo` checked out `ddc8d81`. Tricca_AutoPipette's `dev/tap-branch-demo` branch adds a magenta dev-build frame and a banner to the kiosk, and must never be merged.
  - tapd, autopipette and the kiosk all came back `active`. `tap-branch --pinned` returned to the pinned build and removed the drop-ins.
  - With `PYTHONPATH=/opt/tap-dev/src`, the Python env the services run in imports both `autopipette_kiosk` and `tricca_autopipette` from `/opt/tap-dev/src`. Without it, they come from the store. So the Nix wrapper doesn't stop the branch from taking precedence.
- **Journal on SD verified (#127):** `journal-flush.timer` runs every minute. `/run/log/journal` is empty, and the SD copy's `system.journal` is current to the second.

- **Address (2026-12-07): 192.168.0.111** on `TP-Link_B2B8` (DHCP, still not reserved; it was .110 on 2026-12-03, and .110 again on 2026-12-15). `workstation/setup.sh` defaults to .111.
- **Power-cycled by hand twice on 2026-12-07, at about 11:23 and 11:30** (CST, the rig's clock; owner confirmed). Neither boot's journal survived past 2 s, which led to the #101 root cause: armbian-ramlog sends journald back to RAM after each sync. The boot before those ran from 2026-12-04 17:57 until sometime between 2026-12-07 00:07 and about 10:21, and its end was lost the same way.
- **Deployed 2026-12-04, four primed switches, all `RESULT: ok`** (logs in `/var/lib/tricca-switch/`):

  | Gen | Time | cb1 | tricca-src |
  |---|---|---|---|
  | 15 | 14:21 | `620912a` (#110) | `bf6a13f` |
  | 16 | 15:27 | `39f29ee` (#112) | `6edf2c2` |
  | 17 | 18:58 | `1b00eda` (#113 local config, #114) | `895a5d7` |
  | 18 | 19:14 | `6f0270c` (#117 schemas, #116) | `3985116` |

  Generation 18's store path is `byriwhgz569hd26ab24vcw825x8vcfg0-system-manager`, and the checkout is at `6f0270c`. Not on nick yet: #118 (local-config's deploy-key check fix). #119 is workstation-only.
- **Local config is set up** (#113): `tricca` is in `pipette`, `~/.config/tricca-autopipette` is a checkout of branch `nick` in the local-config repo, with its deploy key in place. The schemas are at `/etc/tricca-autopipette/schemas`.
- **2026-12-04 slowdown** (#120, 57 MB available, SSH timing out): a faulty SD card, per the owner, not the VS Code server that the Remote-SSH sessions left behind. That server's 1.1 GB `~/.vscode-server` is still on disk, and it wasn't running on 2026-12-07.
- **Checked 2026-12-07 after the second power-cycle:** all seven services `active` (the kiosk was still `activating`), Klipper `ready`. Before it: 475 MB available. `tap` takes about 12 s to start (Tricca_AutoPipette#327).

## Status (2026-12-03)

- **The Manta M8P's HDMI connector was torn off** by accident (2026-12-03). The kiosk touchscreen (BTT HDMI5) has no picture now. Its USB touch input still enumerates (`04d9:8030 BTT-HDMI5`).
  - There is no software fix. The CB1 (H616) has a single HDMI output, `card0-HDMI-A-1`, routed only to that connector; it now reads `disconnected`. No other HDMI, DSI or SPI display output is wired up on this board.
  - Fix in hardware: repair or replace the connector, or swap the M8P. Until then use the kiosk through an SSH tunnel (below). Klipper, Moonraker and tapd are unaffected.
- **Network: moved to the lab router `TP-Link_B2B8`** (TL-WR841N, 192.168.0.0/24; the password is on the router label). nick got 192.168.0.110 by DHCP. The NetworkManager profile `TP-Link_B2B8` has autoconnect priority 20; `JamesPhoneNet` (10) stays as the fallback.
  - `wlan1` is a virtual interface on the same chip as `wlan0` (MACs `de:84:03:96:b2:93` and `dc:84:03:96:b0:93`), not a second radio. It can't join a network on another channel: trying knocked `wlan0` off JamesPhoneNet until a power-cycle. Change networks on `wlan0`, under `systemd-run` with a timed fallback to the old network.
  - The kiosk listens on loopback only. From a desktop on the same router: `ssh -N -L 8000:127.0.0.1:8000 tricca@192.168.0.110`, then open `http://localhost:8000`.
  - The address isn't reserved on the router yet, so it may change.
- **Deployed 2026-12-03 13:13:** cb1 `459d406` (tricca-src `86ba739`, #105; plus #104 and #107), system-manager generation 14, store path `xksz3hb4d9jwhjg03s6rrlm090n68cay-system-manager`. This is the first switch without a flake evaluation on nick (#106): `prime.sh --push-only` from a workstation, `/var/lib/tricca-switch/primed` written by hand (sudo had no TTY), then the new build's own `tricca-switch` script run under `systemd-run`. It took about 30 s, with register and activate taking 19 s, against 12–45 min for the old evaluating switch.
  - Log: `/var/lib/tricca-switch/switch-20261203T131339.log` (persistent now), ending `RESULT: ok`.
  - Checked after the switch: profile on generation 14, `/etc/systemd/system/kiosk.service` and the running xinit's `kiosk-xinitrc` both from generation 14's closure, Klipper `ready`, all seven services `active`, onboard running.
  - #104 is live: the kiosk links onboard's theme into `~pipette/.local/share/onboard/themes` on every start, replacing the links made by hand on 2026-12-02.
- **The 12:04 deploy of `12fc012` never activated.** It used the old evaluating `switch`, was still in its first flake eval after about an hour (load 16+, SSH timing out at the banner, Moonraker silent for about 20 min), and the owner power-cycled nick at about 13:00. Nothing was registered: generation 13 stayed consistent. The log was in the RAM-backed `/var/log` and was lost.
- **Unexplained reboot at about 11:10.** No switch was running. The logs were lost to the RAM-backed `/var/log` (#101). onboard came back up after it, on the hand-made theme links.

## Status (2026-12-02)

- **Deployed 2026-12-01 18:06:** cb1 `c30bdaf` (tricca-src `23cbdc7`, #100), system-manager generation 13, store path `15cjc4gnr5vha1x0v8avb870i99i8jha-system-manager`. It was primed from a workstation and switched under `systemd-run` by the kiosk-UI session. The kiosk unit is unchanged from generation 12, and it's in generation 13's closure.
  - Checked 2026-12-02 12:24, after an owner power-cycle: all seven services `active`, Klipper `ready`, no failed units, checkout at `c30bdaf`.
  - Nobody saw this switch's output: its log, `switch-20261201T180527.log`, is 0 bytes. See the next item.
- **`/var/log` is in RAM.** `armbian-ramlog` mounts a 50 MB zram there, and `armbian-truncate-logs` empties `*.log` files every 15 minutes. Switch logs and the journal are lost on every power-cycle (#101). That's why each earlier boot's journal ends after 1–2 s, and why the reboots and network drops couldn't be diagnosed.

## Status (2026-12-01, evening)

- **Deployed 2026-12-01 17:22:** cb1 `1fc6038` (tricca-src `6f047eb`), system-manager generation 12, store path `22zbprvq39xqr1vrcc3mfjfpmhqkd1vx-system-manager`. It was primed from a workstation. The `switch` was cut off between registering and activating, then finished by running the profile's `bin/activate` by hand. See [the incident](../incidents/2026-12-01-nick-switch-cut-off-mid-activation.md).
  - Generation 11 (15:59) was `dc2d3c0` (#94); building `dc2d3c0` gives the same store path `0g775…`. It went through the `switch` helper (the kiosk-UI session saw `switch-20261201T155722.log`), but that log was later lost to the RAM-backed `/var/log` (#101).
  - Checked after activation: all seven services `active`, Klipper `ready`, no failed units, no WARN lines from activation.
- **On-screen keyboard (#80):** works, and the look from #98 now comes from the store: the kiosk-owned Phone-based layout (no Ctrl/Alt/Win, move, settings or quit keys), a flat dark sans theme, 190 px high. The hand-copied prototype theme files were removed. Still to do: #80's acceptance checks, and the page keeping the focused field above the keyboard (kiosk-UI session, Tricca_AutoPipette).

## Status (2026-12-01, afternoon)

- **Deployed 2026-12-01 13:18:** cb1 `1b7c93f` (tricca-src `c5f7224`), system-manager generation 10, store path `04lpjhi9zli7whj42rhvfar2s8w2qc43-system-manager`. A workstation build of `systemConfigs.default` at `1b7c93f` gives the same store path, so nick runs exactly `main`. That includes #90 (Chromium cache clear) and #92 (onboard keyboard).
  - Generation 9 (2026-11-30) was the switch to `372a1aa` (#92). Neither switch was recorded here at the time.
  - Checked at 15:05: Klipper `ready`, no failed units, the kiosk answers on :8000, `onboard` is running.
  - tapd shows one SIGKILL at 13:48. It came from a manual `sudo kill -9` in a `tricca` SSH session, not a crash or OOM. tapd restarted on its own.
  - The switch output wasn't seen, so it hasn't been checked for skipped-file WARN lines.
- **On-screen keyboard (#80): pops up on the rig after two apt packages were added by hand (2026-12-01).** Before that, onboard ran but never appeared, for two reasons:
  - `/usr/bin/gsettings` was missing (`libglib2.0-bin`), so the kiosk's four `gsettings set` lines failed and auto-show stayed off (#96).
  - `gir1.2-atspi-2.0` was missing. Armbian sets `APT::Install-Recommends "0"` and onboard only recommends it, so onboard couldn't import `Atspi` and never saw a focused field.
  - Installed on nick by hand at 16:2x, then a kiosk restart. James confirmed that the keyboard comes up on the Move tab's absolute-position box. Still to do: #80's two acceptance checks, and a look-and-fit review with the kiosk UI.
- **Network:** nick was at 10.36.84.60 on JamesPhoneNet (not the old ethernet 192.168.1.x addresses). It was unreachable around 15:10–15:45 on 2026-12-01, then came back after a reboot. Each previous boot's journal ends 1–2 s after it starts, so the cause isn't recorded.

## Status (2026-11-27)

- **Deployed 2026-11-27:** cb1 `c033e83` (tricca-src `094595a`). The post-switch health check passes, with all seven services OK.
  - Before the first switch, `lead_mm: 8` was added to the three pipette files in `/var/lib/autopipette/config/pipettes`, which the new code requires. Backup: `/var/lib/autopipette/backup-pre-lead-20261127/`. `tap settings` shows the syringe limits scaled for the 8 mm lead.
  - **Deck camera:** a Logitech C270 (`usb-046d_0825_7B27A5C0-video-index0`), set up with `webcam setup` (1280x720 at 15 fps, `/etc/tricca-webcam.env`) and registered in Moonraker as `deck`. It shows on the kiosk Run tab.
  - The kiosk kept showing the old UI from Chromium's cache until `~pipette/.cache/chromium` was cleared by hand; #90 makes `kiosk-pre` clear that cache on every start.
  - `network.hostname` in the system file is still the template's `CHANGE-ME.local`. That's harmless: tapd uses `--local-connect`, and since Tricca_AutoPipette#250 the camera URL no longer uses the hostname.
- **Rig checks:**
  - Passed: #178 (bounds), cb1 #87 (tap on PATH, root shell), #242 (camera).
  - #187, a failed home with a Z switch held: the kiosk pill showed the job as `cancelled`. Still unconfirmed: whether Klipper's error message was shown, and whether the axes read unhomed afterwards.
  - Not done yet: #215 (plate jog), cb1 #80 (on-screen keyboard).
- **Network:** nick dropped off JamesPhoneNet (10.36.84.60 at the time) later on 2026-11-27 while the kiosk stayed up. Not yet diagnosed.

## Status (2026-11-04)

- **Stage 1 deployed and Klipper re-seeded (Path A).** cb1 `88a788a` (tricca-src `713d730`, printer-cfgs `6681d79`), system-manager generation 6. Armbian 26.8.3, kernel 6.18.44, Determinate Nix 3.24.1.
  - The post-switch health check passes.
  - Klipper is `ready` with `mcu` (the M8P), `CB1` and **`octopus`** (Octopus V1.1, our pinned build).
  - tapd sees `plate1`–`plate6` (U V W A B C, 0–350 mm, tip-safe at 0 and 350) and plunger axis P (stage 1).
  - Backups: `/root/moonraker-config-20261029-180642.tgz` (Phase 0) and `/root/moonraker-config-20261030-171721-pre-stage1.tgz` (just before the re-seed).
- **Octopus:** the third board tried. The first two never took an SD flash or showed up on USB, even in ROM DFU mode, and were set aside. See the [Phase 0 survey](nick-phase0-survey.md).
- **Plates 4–6 commissioned 2026-11-03** (drawers, motors and NC home switches fitted). Plates 1–3 are waiting on parts; with no switch fitted they read `TRIGGERED`.
  - E-05: each switch toggles only its own entry (`open` released, `TRIGGERED` pressed). E-11: hard stops catch the drawer past 0 and 350 with no collisions. E-06: `STEPPER_BUZZ` moves the right drawer. `G28 Z`, then `G28 A`, `G28 B`, `G28 C` each home cleanly.
  - Travel: `PLATE_MOVE` to 50 and 350 mm measured 50 and 350 by hand on each plate.
  - The drawer pulleys are GT2 **16T**, not 20T (addendum D51). nick's `octopus-plates.cfg` was edited live to `rotation_distance: 32` for all six plates; with 40, a commanded 50 mm moved 40 mm. The Configs default is now 32 too.
  - `stepper_z3` read `TRIGGERED` with nothing pressed; James fixed the z3 switch wiring, and it now reads `open`.
  - The Octopus home inputs are the headers labelled DIAG3/DIAG4/DIAG5 for plates 4/5/6 (5V / GND / signal; switch on GND and signal). Every DIAG jumper is removed.
- **Next:** plates 1–3 when the parts arrive, the same checks. Then measure the named drawer stops (pipetting and valve positions), write the tapd `drawers` block and make `_PLATE_CFG.safe_stops` match its pipetting stops. `z_safe` stays 0 (fully raised) for now, by owner choice.
- **#29 migration done 2026-10-28** (pipette/liquid JSONs and `rotation_distance: 2`). Gravimetric re-check deferred with the Phase 0 pipetting checks.
- **Network:** wifi `JamesPhoneNet` (priority 10, currently 10.42.97.60), with `NETGEAR12` as fallback. It has also been at 10.191.173.60.

## History

**2026-09-08 — RUNNING for the first time since generation 8.** SD card
replaced (12-15x faster sequential write), ethernet fixed for the first
time ever (Armbian PR #10155, needs kernel ≥6.18), and — after the same
MMC `hung_task` panic recurred on the new card/kernel anyway, even with a
cpufreq-governor mitigation — switched successfully by priming the
closure from a workstation (`./prime.sh 192.168.1.25 tricca`) instead of
building on-device. Two primed switches both completed cleanly in under a
minute each, no panic, no freeze. **All 7 services now `active`**
(klipper-mcu needed a follow-up fix — see below). Full write-ups:
[docs/incidents/2026-09-08-card-swap-ethernet-fix-recurring-mmc-panic.md](../incidents/2026-09-08-card-swap-ethernet-fix-recurring-mmc-panic.md)
and the now-resolved
[docs/incidents/nick-generation-8-upgrade.md](../incidents/nick-generation-8-upgrade.md).

**The panic's root cause is still not understood** — priming is a proven
workaround (avoids the on-device write volume that seems to trigger it),
not a fix. **This is now enforced by the tooling itself, fleet-wide, not
just a followed recommendation**: `switch` and `bootstrap.sh` both refuse
to build/fetch on-device and print prime instructions instead,
permanently (issue #22 was closed 2026-09-24 without a root cause; escape hatch for a genuine emergency:
`FORCE_ON_DEVICE_SWITCH=1`). IP is now `192.168.1.25` on ethernet (not the
old hotspot addresses below). Nick's own `switch` alias is live now (first
successful generation activates it) and carries this gate.

**klipper-mcu follow-up (2026-09-08):** crash-looped after the first
switch (`sched_setscheduler: Operation not permitted`, kernel/cgroup
setup doesn't allow realtime scheduling). Fixed by dropping the `-r` flag
(`modules/klipper.nix`, PR #24) — the module's own comment had already
named this exact contingency. Confirmed active after a second primed
switch.

**Not yet done post-bootstrap:** wifi (ethernet makes this optional now,
but the RTL8189/systemd-networkd race documented in the 2026-09-08
incident doc is still unaddressed if wifi is ever needed), MCU serial
setup via Mainsail for the physical Manta M8P board (separate from the
host `klipper-mcu` process fixed above), splash eyes-on verification, a
real pipette run. Everything below predates this update and is
superseded where it conflicts (in particular: ethernet now works, so the
"still on a mobile hotspot" line is stale, and the IP addresses are
outdated).

Bootstrapped 2026-08-06. All 7 services green and running, but the running
config is **stuck on system-manager generation 8 (built 2026-08-13)** —
repo is current at `main`, but ten switch attempts across five sessions
(2026-08-31 through 2026-09-03) have all failed to activate a new
generation — six of the ten have hard-frozen the machine outright
(physical power cycle required each time; filesystem has survived every
one so far with no corruption). The tenth attempt was the first with every
mitigation flag correctly applied for the whole run (no from-source build,
full I/O tuning, kiosk/autopipette stopped) — it still froze after ~80
minutes of otherwise-healthy operation, ruling out attempt 9's from-source-
build confound and confirming a real, separate I/O ceiling remains. Full
attempt-by-attempt history, root causes, and the mitigation stack:
[docs/incidents/nick-generation-8-upgrade.md](../incidents/nick-generation-8-upgrade.md).

**Root cause found 2026-09-03: the SD card.** Measured on an otherwise idle
nick (SanDisk `SC16G`, 16 GB, manufactured 12/2022):

| Measurement | nick |
|---|---|
| Sequential write, buffered + `fsync` | **3.0 MB/s** |
| Sequential write, `O_DIRECT` | **2.5 MB/s** |
| Sequential read, `O_DIRECT` | 23.8 MB/s (at the high-speed bus ceiling) |
| Small-file write, 500 × 32 KB (nix copy-in shape) | 2.31 MB/s, 74 files/s |
| Average write-request latency (`/sys/block/mmcblk0/stat`) | **~2.9 s** |
| Average read-request latency | 13.8 ms |

Reads run at line rate while writes are ~200× slower per request, so the
host controller, bus and driver are all fine — the card's own flash/
controller is the bottleneck. A plain `dd` of 512 MB was enough to
reproduce the exact starvation signature from the upgrade attempts
(`Connection timed out during banner exchange`, ping dropping rounds) on a
machine doing nothing else. No nix involved. A board that writes at
3 MB/s with multi-second write latency cannot absorb a multi-gigabyte
closure copy-in, and that is the whole incident history.

Contributing factors on the same card: `/` is at **81% used, 2.7 GB free**
(ext4 allocation degrades when full, and there is little room for a large
closure), and the block queue had **no I/O scheduler** (`none`) — FIFO
dispatch with zero read/write fairness, so one write flood parks a queue of
multi-second requests in front of every read. `bfq` is now selected by
`modules/io-tuning.nix`; measured under the same 512 MB `dd`, it leaves
throughput unchanged (3.0 MB/s either way) and keeps sshd's banner
answering (22/22, worst 6.19 s, versus timing out under `none`), but **full
SSH sessions still starve** — 3 of 5 timed out at 20 s during the flood.
A partial mitigation worth keeping, not a fix.

**Action: replace the card.** Software mitigations narrow the window; they
cannot make a 3 MB/s card absorb this workload.

**PSI is not available on this kernel** — `/proc/config.gz` says
`# CONFIG_PSI is not set`, so adding `psi=1` to `armbianEnv.txt` would do
nothing. `/sys/block/mmcblk0/stat` (which is populated, and is where the
latency numbers above came from) is the substitute. `CONFIG_BLK_CGROUP_IOLATENCY`,
`CONFIG_BLK_CGROUP_IOCOST` and `CONFIG_IOSCHED_BFQ` are all `y`, and cgroup v2
exposes `cpuset cpu io memory pids misc`, so per-cgroup I/O limiting is
available if wanted.

**Postmortem logging still doesn't survive a freeze** — found during attempt
10: `/var/log` is zram-backed (RAM disk) on this hardware, so a hard
power-cycle wipes the custom health-sampler log before `armbian-ramlog`'s
`cron.daily` rsync copies it out to `/var/log.hdd`. **systemd's journal is
*not* affected** (*correction 2026-12-07: it is. `armbian-ramlog` and
`armbian-truncate-logs` run `journalctl --relinquish-var`, which sends
journald back to RAM after each sync, so the SD card only gets the journal
up to the last sync; see #101 and `modules/journal-persist.nix`*) —
`/var/log/journal` is a symlink to
`/var/log.hdd/journal`, so journald writes straight to persistent disk and
did capture attempt 10 (3350 lines, going silent at 17:43:01 mid-wifi-
reconnect, the expected cutoff for a hard freeze on any medium). Only our
own sampler log was lost, and only because of where it was written. Fix
plan: [docs/plans/switch-postmortem-logging-fix.md](../plans/switch-postmortem-logging-fix.md).

Still on a mobile hotspot: no wired NIC detected, PHY undetected on onboard
ethernet — worth a hands-on hardware look, may also explain the link
flakiness seen during several attempts (though attempt 10 found nick's own
WAN to be reliably good; it's the local workstation<->nick wifi hop that's
been the flaky part most recently).

Splash rebuild verified at the system level (theme active, plymouth-quit
masked, kernel cmdline has `splash`); on-screen appearance not eyes-on
verified.

`modules/aliases.nix`, `modules/io-tuning.nix`, and their `flake.nix`
wiring are committed on `main` (PR #15) — but gen 8 predates them, so the
new `switch` alias isn't live on nick yet (chicken-and-egg: it only
activates once a switch actually succeeds). Until then, any attempt has to
run the equivalent command by hand with the same flags.

## Axis expansion

In progress (stage 2 since 2026-12-14). Template and rules: [README.md](README.md#axis-expansion-record-template).
No MCU serial IDs in this file: they live only in this machine's
printer.cfg and its backup tarball.

- Phase 0 survey: [nick-phase0-survey.md](nick-phase0-survey.md), 2026-10-29/30; pipetting checks (§5) deferred by the owner
- Migration path: A (re-seed), 2026-10-30
- Backup tarball: `/root/moonraker-config-20261030-171721-pre-stage1.tgz` (Phase 0: `/root/moonraker-config-20261029-180642.tgz`)
- Previous M8P firmware (rollback): —
- Firmware SHA-256:
  - M8P (`mantaFirmware`, USB): —
  - Octopus V1.1 F446 (`octopusFirmware`): `5e585bf3ac7d15b1c60cc6c7ca3621e2e6db24ff94bdc365ce10e79c15bf39bf`
- `_PLATE_CFG.z_safe`: 0 (default, kept by owner choice 2026-11-03)
- Drawer travel (`position_max`): 407 for all six plates (set 2026-11-30); `rotation_distance: 32` (16T pulleys)
- Tip-safe stops (`_PLATE_CFG.safe_stops`, every plate): `[0, 162, 407]`, matching tapd's `drawers` stops load 0 / covered 162 / pipette 407 (confirmed 2026-12-01)
- `_PIPETTE_CFG.home_dir`: +1 (D48 default); `max_travel` 68 (measured 2026-11-04, lead 1:1 re-checked 2026-12-14); stage-2 limits −68…0
- Powered checks (RB1 §3.7): E-05, E-06, E-11 pass for plates 4–6 (2026-11-03) and plates 1–3 (2026-11-16), with `G28` and the 50/350/0 travel test on all six; E-08, E-10, E-12 not run
- Commissioning tests M-01…M-19, M-23: —
- Stage 2 deployed: 2026-12-14, by hand-editing the machine config on cb1 `11f9ce5` (tricca-src `3345633`); M-21 passed, M-20 owed
