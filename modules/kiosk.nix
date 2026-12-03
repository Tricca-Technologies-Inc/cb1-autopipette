# Chromium kiosk on tty1 for non-technical users.
#
# Deliberate impurity: X server and Chromium come from apt (/usr/bin), not
# nixpkgs. Chromium from nixpkgs works on aarch64-linux but is a very large
# closure, and Armbian's apt build is already proven on this board (xinit +
# xserver-xorg quirks were solved on the apt stack). Nix owns the service
# units and scripts; apt owns the two big desktop binaries. Revisit if you
# want a 100%-nix closure.
#
# Boot flow preserves the Plymouth splash-to-kiosk handoff: the kiosk waits
# until the AutoPipette backend answers HTTP before starting X, so the user
# never sees a console or a dead page.

{ pkgs, ... }:
let
  user = "pipette";
  url = "http://127.0.0.1:8000"; # keep in sync with modules/autopipette.nix

  # Onboard theme and colour scheme (issue #80). The colours are
  # provisional: they copy the kiosk UI's current dark palette until the
  # rebrand palette is chosen.
  onboardTheme = ./onboard;

  # writeScript, NOT writeText: xinit execs this file as the X client, so it
  # must be executable. writeText (mode 444) makes X start and immediately
  # tear down with no client — a silent ~1s restart loop.
  xinitrc = pkgs.writeScript "kiosk-xinitrc" ''
    #!/bin/sh
    # ABSOLUTE path, not bare `xset`: the kiosk unit's PATH is nix-store-only
    # (same failure class as kioskPre's plymouth call below) -- a bare-name
    # lookup fails silently and these three screen-blanking/DPMS/screensaver
    # disables never actually ran. Found live on nick 2026-08-07 (three
    # "xset: not found" lines in the boot journal, non-fatal since chromium
    # still execs after, but the kiosk was blanking/screensaving anyway).
    /usr/bin/xset s off
    /usr/bin/xset -dpms
    /usr/bin/xset s noblank
    # On-screen keyboard (issue #80): onboard pops up when Chromium focuses
    # a text field. Focus reaches onboard over the AT-SPI accessibility bus,
    # which needs a session D-Bus: re-exec this script under one if the
    # login session didn't provide it. Onboard reads its settings over the
    # same bus (dconf), so they're set here on every start rather than
    # shipped as a file. A rig whose bootstrap predates onboard has no
    # /usr/bin/onboard and starts the kiosk exactly as before.
    keyboard_args=""
    if [ -x /usr/bin/onboard ]; then
      if [ -z "$DBUS_SESSION_BUS_ADDRESS" ]; then
        exec /usr/bin/dbus-run-session -- "$0"
      fi
      # gsettings is apt's libglib2.0-bin. Without it every `set` below
      # fails, onboard runs but never auto-shows, and the only trace is a
      # "not found" line in the kiosk journal (nick, 2026-12-01).
      if [ ! -x /usr/bin/gsettings ]; then
        echo "kiosk: /usr/bin/gsettings missing (apt install libglib2.0-bin); onboard will not auto-show" >&2
      fi
      # Without this, onboard asks in a dialog whether to turn
      # accessibility on, and auto-show stays off until someone answers.
      /usr/bin/gsettings set org.gnome.desktop.interface toolkit-accessibility true
      /usr/bin/gsettings set org.onboard.auto-show enabled true
      /usr/bin/gsettings set org.onboard.window docking-enabled true
      /usr/bin/gsettings set org.onboard.window.landscape dock-expand true
      # Look and fit (issue #80). The layout is onboard's own Phone layout,
      # minus the Return popup's settings and move keys: no Ctrl/Alt/Win
      # (no way to chord out of the kiosk) and no quit key (Small and Grid
      # have one, which closes onboard until the next kiosk restart). It's
      # rebuilt from apt's copy on every start, so it tracks the installed
      # onboard; its SVGs and includes are linked in next to it, because
      # onboard resolves them relative to the layout file.
      ob_layouts=/usr/share/onboard/layouts
      ob_dir="$HOME/.local/share/onboard/layouts"
      if [ -r "$ob_layouts/Phone.onboard" ]; then
        /usr/bin/mkdir -p "$ob_dir"
        for f in Phone-Alpha.svg Phone-Numbers.svg Phone-Syms.svg Phone-Emoji.svg \
                 key_defs.xml word_suggestions.xml images; do
          /usr/bin/ln -sfn "$ob_layouts/$f" "$ob_dir/$f"
        done
        /usr/bin/sed -e 's/id="Phone"/id="TriccaKiosk"/' \
          -e '/<key id="settings"\/>/d' -e '/<key id="move"\/>/d' \
          "$ob_layouts/Phone.onboard" > "$ob_dir/TriccaKiosk.onboard"
        /usr/bin/gsettings set org.onboard layout "$ob_dir/TriccaKiosk.onboard"
      fi
      # onboard looks up a theme's <color_scheme> BY NAME in
      # ~/.local/share/onboard/themes and /usr/share/onboard/themes, not
      # next to the theme file. If it's missing there, onboard crashes at
      # startup with FileNotFoundError, and the kiosk runs with no keyboard
      # (nick, 2026-12-02). Link both files in from the store on every
      # start, and point the color-scheme key at the store copy too.
      ob_themes="$HOME/.local/share/onboard/themes"
      /usr/bin/mkdir -p "$ob_themes"
      /usr/bin/ln -sfn ${onboardTheme}/TriccaKiosk.theme "$ob_themes/TriccaKiosk.theme"
      /usr/bin/ln -sfn ${onboardTheme}/TriccaKiosk.colors "$ob_themes/TriccaKiosk.colors"
      /usr/bin/gsettings set org.onboard theme "$ob_themes/TriccaKiosk.theme"
      /usr/bin/gsettings set org.onboard.theme-settings color-scheme "$ob_themes/TriccaKiosk.colors"
      # 190 of the screen's 480 px; the page keeps the focused field visible.
      /usr/bin/gsettings set org.onboard.window.landscape dock-height 190
      /usr/bin/gsettings set org.onboard.keyboard audio-feedback-enabled false
      /usr/bin/gsettings set org.onboard show-status-icon false
      /usr/bin/gsettings set org.onboard.lockdown disable-touch-handles true
      /usr/bin/onboard &
      # Chromium exposes its page to AT-SPI only when asked to.
      keyboard_args="--force-renderer-accessibility"
    fi

    # NO xsetroot here: it would paint over the retained splash frame that
    # "-background none" preserves — the logo should survive until Chromium paints.
    #
    # No window manager runs here (deliberately minimal), so nothing answers
    # the _NET_WM_STATE_FULLSCREEN request `--kiosk` relies on -- Chromium
    # falls back to a ~10px-inset default window, leaving a border of the
    # framebuffer console visible all around it (found on nick 2026-09-09,
    # photo showed boot log text peeking above/left of the UI). Query the
    # real screen size and force the window to it explicitly instead of
    # depending on WM negotiation. ABSOLUTE paths: same nix-store-only PATH
    # issue as the xset calls above.
    screen_size="$(/usr/bin/xdpyinfo | /usr/bin/awk '/dimensions:/{print $2}')"
    width="$(echo "$screen_size" | /usr/bin/cut -dx -f1)"
    height="$(echo "$screen_size" | /usr/bin/cut -dx -f2)"
    window_size_args=""
    if [ -n "$width" ] && [ -n "$height" ]; then
      window_size_args="--window-position=0,0 --window-size=$width,$height"
    fi
    exec /usr/bin/chromium \
      --kiosk \
      $window_size_args \
      $keyboard_args \
      --default-background-color=00000000 \
      --noerrdialogs \
      --disable-infobars \
      --disable-session-crashed-bubble \
      --check-for-update-interval=31536000 \
      ${url}
  '';

  kioskPre = pkgs.writeShellScript "kiosk-pre" ''
    # Runs as root (PermissionsStartOnly). Block until the backend serves,
    # then drop whichever splash mechanism this image has:
    #  - old blob/kernel-bootsplash world: sysfs node
    #  - new world: plymouth with the armbian theme
    # Neither present -> no-op (console was silenced via armbianEnv.txt).
    until ${pkgs.curl}/bin/curl -sf -o /dev/null ${url}; do
      sleep 1
    done
    if [ -e /sys/devices/platform/bootsplash.0/enabled ]; then
      echo 0 > /sys/devices/platform/bootsplash.0/enabled || true
    elif [ -x /usr/bin/plymouth ]; then
      # ABSOLUTE path, not `command -v`: the unit's PATH is nix-store-only,
      # so PATH lookups can never find apt binaries — the check silently
      # fails, plymouthd keeps the VT/DRM, and X dies instantly.
      # (Same failure class as moonraker needing iproute2 on its path.)
      /usr/bin/plymouth quit --retain-splash || true
    fi
    # Drop Chromium's HTTP cache so a switch can't leave the kiosk on old
    # UI files: pages cached before the backend sent Cache-Control carry a
    # 1970 Last-Modified (nix store mtime), so Chromium's heuristic keeps
    # them fresh for years and never revalidates. The cache dir holds
    # nothing else; the profile is in ~/.config.
    rm -rf /var/lib/autopipette/.cache/chromium
  '';

  kioskScript = pkgs.writeShellScript "kiosk-start" ''
    exec /usr/bin/xinit ${xinitrc} -- /usr/bin/X :0 vt1 -background none -nolisten tcp -nocursor
  '';
in
{
  config = {
    # Debian's plymouth-quit.service kills the splash as soon as boot
    # "finishes" — before the kiosk starts — which un-does the retain-splash
    # handoff and lets console text + Chromium's white first paint show.
    # Neutralize both units (ConditionPathExists never true); the kiosk's
    # pre-script is then the only thing that quits plymouth.
    # Note: if the kiosk ever fails to start, the splash stays on screen —
    # debugging is via SSH/serial by design.
    environment.etc."systemd/system/plymouth-quit.service.d/tricca.conf".text = ''
      [Unit]
      ConditionPathExists=/nonexistent
    '';
    environment.etc."systemd/system/plymouth-quit-wait.service.d/tricca.conf".text = ''
      [Unit]
      ConditionPathExists=/nonexistent
    '';

    systemd.services.kiosk = {
      description = "Chromium kiosk for AutoPipette UI";
      # multi-user.target, NOT graphical.target: the minimal Armbian image's
      # default target is multi-user, so a graphical.target hook never fires
      # and the kiosk sits "inactive (dead)" forever.
      wantedBy = [ "multi-user.target" ];
      after = [
        "autopipette.service"
        "systemd-user-sessions.service"
      ];
      wants = [ "autopipette.service" ];
      conflicts = [ "getty@tty1.service" ];
      # Chromium's own apt-shipped /etc/chromium.d/dev-shm hook shells out to
      # `findmnt` by bare name (a script we don't control, unlike kioskPre
      # above, so an absolute path isn't an option here). Same failure class
      # as moonraker needing iproute2 on its path (modules/moonraker.nix): the
      # unit's PATH is otherwise nix-store-only, so the lookup fails silently
      # and the hook's /dev/shm mount-flags check never runs.
      path = [ pkgs.util-linux ];
      serviceConfig = {
        User = user;
        PAMName = "login";
        TTYPath = "/dev/tty1";
        StandardInput = "tty";
        # X needs the tty on stdin, but stdout/stderr go to the journal —
        # otherwise chromium/xinit errors only flash by on tty1 and
        # journalctl -u kiosk shows nothing useful.
        StandardOutput = "journal";
        StandardError = "journal";
        UtmpIdentifier = "tty1";
        ExecStartPre = "${kioskPre}";
        PermissionsStartOnly = true; # preStart as root (sysfs write); X as ${user}
        ExecStart = kioskScript;
        Restart = "always";
        RestartSec = 3;
      };
    };
  };
}
