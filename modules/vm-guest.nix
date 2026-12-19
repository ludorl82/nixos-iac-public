## The k3s worker VMs (worker3, worker4, worker5): headless guests whose only
## console is the serial port (`virsh console <vm>` on whichever vmHost runs
## them — no screen, no VNC).
##
## Until 2026-10-24 none of them sent anything to that port: no `console=`
## on the kernel command line, so no boot messages and no serial getty. A
## guest that hung could not be looked at — worker5's 15 h hang on
## 2026-10-23 was only diagnosed through its qxl screen, the very device that
## caused it. ttyS0 comes LAST so it is the primary console (/dev/console:
## systemd's status lines and emergency shell land there), and
## systemd-getty-generator then starts serial-getty@ttyS0 on its own.
##
## Takes effect at the guest's next boot (the command line is read at boot).
{ ... }:
{
  boot.kernelParams = [ "console=tty0" "console=ttyS0,115200n8" ];
}
