# Ships robin's logs to Loki — the host journal, and Asterisk's own log file.
#
# WHY (2026-10-29). The k3s Alloy DaemonSet collects the journal of every
# cluster node and the output of every pod; robin is a VM, not a node, so
# nothing it logged reached Loki. When Bob's line misbehaved (the hang-up
# that stalled once, 2026-10-29), the only record was on robin itself.
# Same pattern as coquille (console-log-shipping.nix).
#
# Asterisk writes calls, registration and SIP trouble to
# /var/log/asterisk/messages (notice, warning, error, verbose), not to the
# journal. That file is shipped as `unit="asterisk"`, so one Grafana query
# shape covers both: {host="robin", unit="asterisk"}. Only new lines
# (tail_from_end): what the file held before was never meant to leave robin.
#
# LABELS MIRROR THE DAEMONSET: `host`, and `unit` for journal lines.
# Plain HTTP to loki.lab.example, like coquille: on the lab network, no
# credentials.
{ ... }:
{
  services.alloy.enable = true;

  environment.etc."alloy/config.alloy".text = ''
    loki.write "default" {
      endpoint {
        url = "http://loki.lab.example/loki/api/v1/push"
      }
    }

    // ---- host journal — same rules as the k3s DaemonSet ----
    loki.relabel "journal" {
      forward_to = []
      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }
      // one stream per ssh login would exhaust the stream limit
      rule {
        source_labels = ["unit"]
        regex         = "session-[0-9]+\\.scope"
        target_label  = "unit"
        replacement   = "session.scope"
      }
    }

    loki.source.journal "read" {
      forward_to    = [loki.write.default.receiver]
      relabel_rules = loki.relabel.journal.rules
      labels        = { host = "robin" }
    }

    // ---- Asterisk's log file (world-readable, 0644) ----
    loki.source.file "asterisk" {
      targets       = [{ "__path__" = "/var/log/asterisk/messages", host = "robin", unit = "asterisk" }]
      forward_to    = [loki.write.default.receiver]
      tail_from_end = true
    }
  '';
}
