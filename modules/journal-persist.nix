# Keep the systemd journal on the SD card (issue #101).
#
# Armbian's armbian-ramlog links /var/log/journal to the SD card
# (/var/log.hdd/journal), but its sync runs `journalctl --flush` and then
# `journalctl --relinquish-var`, and armbian-truncate-logs (cron, every
# 15 min) relinquishes again whenever /run/log/journal is empty. Each puts
# journald back on /run/log/journal (RAM), so the SD card only had the
# journal up to the last sync (boot, the daily logrotate, or a full
# /var/log), and a power-cycle lost the rest: on nick, every reset boot's
# journal ended 2 s in.
#
# `journalctl --flush` moves what's in /run to the SD card and switches
# journald back to it, so running it every minute bounds the loss to about
# a minute without patching Armbian's scripts. The *.log files stay in
# Armbian's RAM log. journald's own size cap (SystemMaxUse=20M in
# /etc/systemd/journald.conf) still applies.
#
# journalctl is the apt one: absolute path (hard-won rule 1).
_: {
  config.systemd = {
    services.journal-flush = {
      description = "Flush the journal from RAM to the SD card (armbian-ramlog, #101)";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "/usr/bin/journalctl --flush";
      };
    };
    timers.journal-flush = {
      description = "Flush the journal to the SD card every minute (#101)";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "1min";
        AccuracySec = "5s";
      };
    };
  };
}
