# 2026-12-01: nick's switch cut off mid-activation (profile ahead of /etc)

## Summary

A `switch` on nick, run over a time-limited non-interactive SSH session, was
killed when that session hit its timeout. system-manager had already
registered the new generation (the profile pointed at generation 12) but had
not activated it: the units under `/etc/systemd/system` still came from
generation 11. The switch helper's own epilogue still ran
`systemctl start autopipette kiosk`, so the kiosk came back up, on the old
xinitrc. Nothing failed, every service was `active`, and the profile showed the
new generation. The only sign was that the new kiosk behaviour (the onboard
theme from #98) wasn't there.

## Timeline (nick, CST)

- 17:05: nick's checkout moved to `1fc6038` (#95–#98 on `main`). `./prime.sh`
  pushed `22zbprvq…-system-manager`.
- ~17:07: `switch` started via `ssh … 'sudo bash -lc switch'` under a
  900 s client-side `timeout`.
- ~17:07–17:19: the helper's primed check (`nix build --dry-run`, a full
  flake evaluation) ran on-device. Load average reached ~12, and new SSH
  connections timed out during the banner exchange. This was not a freeze:
  ping answered and the host recovered by itself.
- 17:19:38: system-manager switch started (the sampler log
  `/var/log/tricca-switch/switch-20261201T171938.log` begins here).
- 17:21:02: profile `system-manager-12-link` created. The client-side
  `timeout` then killed the SSH session, and the activation died with it.
- 17:21:09: kiosk restarted, still on generation 11's units. All services
  `active`, Klipper `ready`.
- 17:22: found because the running xinit used `sbsasrsy…-kiosk-xinitrc` while
  generation 12's closure contains `081s7799…-kiosk-xinitrc`, and
  `/etc/systemd/system/kiosk.service` still linked to generation 11's unit.
- 17:22: fixed by running generation 12's own activation, detached from SSH:
  `sudo systemd-run --unit=tricca-activate-gen12 --collect /nix/store/22zbprvq…-system-manager/bin/activate`.
  "All jobs finished", no WARN lines. The kiosk then ran the new xinitrc and
  onboard's theme came from the store.

## Lessons

- **A profile link isn't proof of activation.** Check that
  `/etc/systemd/system/<unit>` resolves into the new generation's closure,
  or that a running process uses the new store path. Hard-won rule 3
  ("a clean switch ≠ machine matches repo") has one more case.
- **Don't run `switch` from a session that can die.** Use a real terminal,
  `tmux`, or `systemd-run`. The on-device primed check alone can take
  ~12 minutes of heavy load on a 1 GB CB1.
- **Recovery for a half-activated generation** needs no rebuild: run the
  profile's own `bin/activate` (detached), then the usual checks.

## Also seen that day

Generation 11 (`0g775…`, `dc2d3c0`, #94) was switched at 15:59. **Correction
(2026-12-02):** this section first said it left no `/var/log/tricca-switch`
log. It did: the kiosk-UI session saw `switch-20261201T155722.log` at 15:57.
That log, and this incident's own `switch-20261201T171938.log`, are now gone,
and the two remaining switch logs are 0 bytes. The cause is that `/var/log`
on Armbian is a 50 MB zram (`armbian-ramlog`), emptied by
`armbian-truncate-logs` every 15 minutes and lost on any power-cycle. The
switch helper's log isn't the postmortem trail it was designed to be (#101).
