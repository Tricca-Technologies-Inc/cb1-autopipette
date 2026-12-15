# Remote access over a Tailscale tailnet (issue #145, ADR-0012). Phase 1
# of remote access: the kiosk and Mainsail stay bound to loopback, and
# `tailscale serve` is the only way in from the tailnet. The tailnet's
# policy (docs/tailnet-policy.hujson) decides who reaches which port.
#
# Not nixpkgs' services.tailscale: that's a NixOS module, which doesn't
# apply under system-manager. The unit below follows upstream's
# tailscaled.service (shipped in pkgs.tailscale), plus a Nix PATH for the
# tools tailscaled shells out to (hard-won rule 1).
#
# Per-rig state, never in the repo: /var/lib/tailscale (the node key from
# the one-time `tailscale up`, README "Remote access"). Until that sign-in,
# tailscaled runs logged out and tailscale-serve skips.
{ pkgs, ... }:
let
  ts = "${pkgs.tailscale}/bin/tailscale";
  # Every app request on :443 carries this capability's grants from the
  # tailnet policy as a header, so the kiosk can read the user's role
  # (Tricca_AutoPipette#382).
  appCap = "tricca.ca/cap/autopipette";
  # Serve config lives in tailscaled's state, so this only has to match the
  # repo after each boot or switch. Reset first so a mapping removed here
  # doesn't linger on the rig.
  serveApply = pkgs.writeShellScript "tailscale-serve-apply" ''
    set -eu
    state=$(${ts} status --json --peers=false 2>/dev/null | ${pkgs.jq}/bin/jq -r '.BackendState // ""') || state=""
    case "$state" in
      Running) ;;
      NeedsLogin | NeedsMachineAuth | Stopped)
        echo "tailnet not signed in ($state); see README \"Remote access\". Nothing served."
        exit 0
        ;;
      *)
        echo "tailscaled not ready (state: ''${state:-none}); will retry"
        exit 1
        ;;
    esac
    ${ts} serve reset
    # Kiosk (modules/autopipette.nix).
    ${ts} serve --bg --https=443 --accept-app-caps=${appCap} http://127.0.0.1:8000
    # Deck camera (modules/webcam.nix), at the path Mainsail's nginx uses, so
    # Moonraker's relative stream URL works through either.
    ${ts} serve --bg --https=443 --set-path=/webcam/ http://127.0.0.1:8080
    # Mainsail (modules/mainsail.nix).
    ${ts} serve --bg --https=8443 http://127.0.0.1:8001
    ${ts} serve status
  '';
in
{
  config = {
    environment.systemPackages = [ pkgs.tailscale ];
    # `sudo tailscale up` needs it outside the login-shell PATH (rule 12).
    systemd.tmpfiles.rules = [ "L+ /usr/local/bin/tailscale - - - - ${ts}" ];

    systemd.services.tailscaled = {
      description = "Tailscale node agent";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-pre.target" ];
      after = [
        "network-pre.target"
        "NetworkManager.service"
        "systemd-resolved.service"
      ];
      path = with pkgs; [
        iptables
        iproute2
        procps
        getent
        kmod
      ];
      serviceConfig = {
        Type = "notify";
        ExecStart = "${pkgs.tailscale}/bin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --port=41641";
        ExecStopPost = "${pkgs.tailscale}/bin/tailscaled --cleanup";
        Restart = "on-failure";
        RuntimeDirectory = "tailscale";
        RuntimeDirectoryMode = "0755";
        StateDirectory = "tailscale";
        StateDirectoryMode = "0700";
        CacheDirectory = "tailscale";
        CacheDirectoryMode = "0750";
      };
    };

    systemd.services.tailscale-serve = {
      description = "Serve the kiosk, camera and Mainsail on the tailnet";
      wantedBy = [ "multi-user.target" ];
      requires = [ "tailscaled.service" ];
      after = [ "tailscaled.service" ];
      unitConfig = {
        StartLimitIntervalSec = 600;
        StartLimitBurst = 10;
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = serveApply;
        Restart = "on-failure";
        RestartSec = 15;
      };
    };
  };
}
