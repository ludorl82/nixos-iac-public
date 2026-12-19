# Ships the journal of a host that is not a k3s node to Loki, like robin and
# coquille: the cluster's Alloy DaemonSet never sees it. Journal only, with
# the DaemonSet's labels (`host`, `unit`): {host="<hostname>"} in Grafana.
# Imported by aria, nova and (via arcade-desktop.nix) arcade1/arcade2 (moved out of hosts/aria on 2026-11-04, when the
# speaker went to nova).
# Plain HTTP to loki.lab.example from VLAN 50, no credentials.
#
# Alloy costs ~100 MB; on aria's 2 GB that is accepted, the journal being
# the only record of what a headless Pi did.
{ config, ... }:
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
      labels        = { host = "${config.networking.hostName}" }
    }
  '';
}
