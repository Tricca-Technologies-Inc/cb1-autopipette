# Tailscale from Nix; `tailscale serve` is the only way in from the tailnet

Remote access to a rig (issue #145) goes over a Tailscale tailnet owned by
the Tricca-Technologies-Inc GitHub organisation. Tailscale comes from the
pinned nixpkgs (`modules/tailscale.nix`), not from Tailscale's apt
repository: it's an ordinary daemon with no kernel, Xorg or hardware
coupling, so ADR-0001 puts it on the Nix side, and pinning it means the
`--accept-app-caps` flag the kiosk's roles depend on can't change under us
with an apt upgrade. nixpkgs' `services.tailscale` is a NixOS module and
doesn't apply under system-manager, so the module carries its own copy of
upstream's `tailscaled.service`.

The kiosk, tapd, Moonraker and Mainsail keep their binds. The tailnet
reaches them only through `tailscale serve` (kiosk and camera on :443,
Mainsail on :8443), and the tailnet policy (`docs/tailnet-policy.hujson`)
grants those ports to operators and developers and SSH to developers only.
This is Tricca_AutoPipette's ADR-0002 shape: a same-box proxy in front of
an unchanged loopback bind.

The rig doesn't take the tailnet's DNS (`--accept-dns=false`):
NetworkManager keeps owning `/etc/resolv.conf`, and the rig never needs to
resolve tailnet names itself.

## Consequences

- The node key in `/var/lib/tailscale` is per-rig state, created by a
  one-time `tailscale up` at the rig. Rigs are tagged `tag:rig`, so the
  key doesn't expire and isn't tied to whoever signed in.
- The serve mappings are reapplied from the repo on every boot and switch
  (`tailscale-serve.service`), so a mapping changed by hand on a rig is
  overwritten.
- Moonraker and Mainsail stay open to the LAN as before (owner's choice,
  2026-12-14). The tailnet adds no LAN exposure, and the tailnet range
  `100.64.0.0/10` isn't in Moonraker's `trusted_clients`.
