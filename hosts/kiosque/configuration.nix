## kiosque: the rack's screen, on its own machine. An X9SCM-F (Xeon E3-1230 V2,
## 32 GB) — the board vega ran on until it moved to an X11SRA — in a
## Q300L on a rack shelf. Ludo's decision of 2026-10-13/14: the kiosk leaves
## stella so that stella's reboots and game mode no longer take the rack's
## screen with them, and the RTX 3050 goes back to k3s alone.
##
## The kiosk (modules/kiosk.nix, `driver = "radeon"`) moved here from stella
## on 2026-10-14, with the numpad and the rack keyboard. The host itself
## was installed the same day (#180).
##
## Hardware, read from the installer on 2026-10-14 (not from memory):
##   - Matrox G200eW (06:03.0, mgag200): the onboard VGA, the BMC's iKVM, the
##     console — the role the ASPEED plays on stella.
##   - Radeon "Cedar" (02:00.0, 1002:68f9, 1 GB, `radeon` driver — TeraScale 2,
##     too old for amdgpu): DVI, HDMI, VGA; its HDMI is in the BenQ. The
##     future kiosk seat.
##   - Renesas uPD720201 USB 3 card (03:00.0): for the capture cards.
##   - enp0s25 (82579LM, 02:00:00:00:00:01) is the cabled port; eno1
##     (82574L) and a USB Ethernet adapter are unused.
{ lib, ... }:
{
  imports = [ ./hardware-configuration.nix ../../modules/private-ca.nix ../../modules/caps-ctrl.nix ../../modules/kiosk.nix ];

  networking.hostName = "kiosque";

  labo.gpus = [
    { slot = "02:00.0"; id = "1002:68f9"; audioId = "1002:aa68"; model = "Radeon HD 5000/6000/7350"; die = "Cedar"; vram = "1 Go"; }
  ];

  # The rack kiosk, on the Radeon's HDMI into the BenQ, as logind seat1; the
  # Matrox (VGA, the BMC's iKVM) keeps the console. Keys (Ludo): 3 = luna
  # (stella until 2026-10-16), 4 = bob (2026-10-09); 5 = this host's own
  # console (2026-10-14; 6 and 7, the work laptop's two screens through
  # luna, were removed on 2026-10-20: not needed on the kiosk); 2 = stella,
  # the X11SRA-RF that was encodeur (2026-10-17); 1 = vega (eventreur), through
  # its HDMI output and a capture card on this box (2026-10-18). Numpad:
  # "SINO WEALTH Gaming KB" (258a:003a = 9610:58), read with evtest on stella.
  labo.kiosk = {
    enable = true;
    driver = "radeon";
    desktops = [
      # vega has no BMC: its HDMI goes into a UGREEN 15389 (MacroSilicon, USB 3,
      # MJPEG 1080p60 listed by v4l2-ctl) on this box's Renesas USB 3 card. Its
      # own serial, so by-id is safe here (unlike luna's two 25173). Served on
      # 127.0.0.1:8101 only, no tunnel.
      # Its keyboard and mouse: a CH9329 in vega's USB, wired (TX, RX, GND
      # only, nothing on 5V) to a DSD TECH SH-U09C5 (FTDI) in this box's
      # USB (2026-10-20). While face 1 is shown, the rack keyboard and mice
      # drive vega; the numpad stays the kiosk's, to leave the face.
      { kind = "capture"; name = "vega"; key = 1;
        device = "/dev/v4l/by-id/usb-MACROSILICON_UGREEN_15389_20230204-video-index0";
        hid = "/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_EXAMPLE0-if00-port0"; }
      { kind = "bmc"; name = "stella"; key = 2; }
      { kind = "bmc"; name = "luna"; key = 3; }
      { kind = "bmc"; name = "bob"; key = 4; }
      # The X9SCM's iKVM is Java only: kiosque's console is a terminal here.
      { kind = "console"; name = "kiosque"; key = 5; }
    ];
    numpad = [ "9610:58:SINO_WEALTH_Gaming_KB" ];
    # Every face stays live (Ludo, 2026-10-20): no login to wait for after
    # the screen wakes. Each BMC keeps one iKVM session open.
    keepSessions = true;
    # The kiosk's screen on the Mac (Ludo, 2026-10-20): wayvnc on 127.0.0.1,
    # through `ssh -L 5900:127.0.0.1:5900 ludorl82@kiosque.lab.example`.
    vnc = true;
    # The cube; sway takes over by itself if Wayfire keeps dying.
    compositor = "wayfire";
    numpadDevice = "/dev/input/by-id/usb-SINO_WEALTH_Gaming_KB-event-kbd";
  };

  networking.useNetworkd = true;
  networking.useDHCP = false;

  systemd.network = {
    enable = true;
    netdevs."10-vlan10" = {
      netdevConfig = { Name = "vlan10"; Kind = "vlan"; };
      vlanConfig.Id = 10;
    };
    # The cabled port, by MAC: a trunk with VLAN 10 tagged (checked from the
    # installer on 2026-10-14: 192.0.2.254 answered on a test vlan10) and
    # VLAN 50 native. The untagged side takes a DHCP lease but NO route and
    # NO DNS from it: it is a way back in from VLAN 50 (bob, coquille, the
    # Mac are on-link there) if VLAN 10 is ever misconfigured, never the
    # path out. The default route stays on vlan10 alone.
    #
    # Type = "ether" is LOAD-BEARING: a VLAN netdev inherits its parent's MAC,
    # so a match on the MAC alone also caught vlan10, and this file sorts
    # before 20-vlan10 — vlan10 came up in DHCP with no address and no route
    # (first boot, 2026-10-14; fixed from the VLAN 50 side).
    networks."10-uplink" = {
      matchConfig = { MACAddress = "02:00:00:00:00:01"; Type = "ether"; };
      vlan = [ "vlan10" ];
      networkConfig.DHCP = "ipv4";
      dhcpV4Config = { UseGateway = false; UseRoutes = false; UseDNS = false; UseNTP = false; };
      linkConfig.RequiredForOnline = "no";
    };
    # IPv6 follows the hex(last-octet) convention: .10 -> ::a.
    networks."20-vlan10" = {
      matchConfig.Name = "vlan10";
      address = [
        "192.0.2.10/23"
        "2001:db8:50:a::a/64"
      ];
      routes = [ { Gateway = "192.0.2.254"; } ];
      networkConfig = { DHCP = "no"; DNS = "192.0.2.254"; IPv6AcceptRA = true; };
      # "~.": pfSense's Unbound answers everything, or resolved falls back to
      # public servers that cannot see lab.example (the worker5/encodeur trap).
      domains = [ "lab.example" "example.com" "~." ];
    };
  };
  networking.search = [ "lab.example" "example.com" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  users.users.ludorl82 = {
    isNormalUser = true;
    # Console password = KeePass entry "Linux", as on the other hosts: only
    # its sha-512 hash, seeded by hand (root 600, never in git). Missing file
    # = the account stays locked; SSH is key-only either way.
    hashedPasswordFile = "/var/lib/secrets/ludorl82.hash";
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    ];
  };
  security.sudo.wheelNeedsPassword = false;

  services.openssh.enable = true;

  ## A hang must end in a reboot and leave a trace (2026-10-25).
  ##
  ## Between 01:00 and 04:31 that night kiosque froze hard: the journal stops
  ## on an ordinary logrotate, no kernel message, pstore empty, nothing in the
  ## BMC's event log but the fans, and the box stayed dead for 17 h until it
  ## was power-cycled by hand. The cause is unknown (the old `radeon` driver
  ## under Wayfire and ~40 Chromium processes is the suspect). So:
  ##  - the hardware watchdog (/dev/watchdog0, intel_oc_wdt here): systemd
  ##    pets it every 30 s; if PID 1 stops, the board resets in 60 s;
  ##  - a detected soft/hard lockup or a task stuck in D state becomes a
  ##    panic, and a panic reboots in 10 s instead of sitting on the screen.
  ##    hung_task_panic is safe here: kiosque mounts no NFS;
  ##  - journald writes to disk every 30 s instead of every 5 min, so the
  ##    last minutes before a freeze are not lost.
  systemd.settings.Manager.RuntimeWatchdogSec = "60s";
  boot.kernelParams = [ "softlockup_panic=1" "hardlockup_panic=1" "hung_task_panic=1" "panic=10" ];
  services.journald.settings.Journal.SyncIntervalSec = "30s";

  system.stateVersion = "26.11";
}
