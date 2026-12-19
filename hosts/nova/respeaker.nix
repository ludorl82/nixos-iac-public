## ReSpeaker 2-Mics Pi HAT V2.0 (Seeed) on nova, the Pi 5 (2026-11-04): a
## TLV320AIC3104 codec on the header's I2C (0x18) and I2S on GPIO 18-21.
## A change here needs a reboot: the device tree is read at boot only.
##
## SEEED'S OVERLAY, NEARLY AS IS. aria (Pi 4) booted the MAINLINE kernel,
## whose device tree lacks the labels Seeed's overlay targets, so aria carried
## a translation (git history: hosts/aria/respeaker.nix). nova boots the
## Raspberry Pi VENDOR kernel (nixos-raspberrypi, like worker1/worker2), and
## its bcm2712-rpi-5-b.dtb has them all, read from worker1's DTB on
## 2026-11-04 (__symbols__):
##   i2c1             -> rp1/i2c@74000   (GPIO 2/3, the header's I2C)
##   i2s_clk_consumer -> rp1/i2s@a4000   (with pinctrl, DMA and sound-dai-cells)
##   sound            -> soc/sound
## So this is seeed-linux-dtoverlays overlays/rpi/respeaker-2mic-v2_0-overlay.dts
## with two changes: `compatible` names the Pi 5 (NixOS skips an overlay whose
## compatible does not match the DTB; Seeed lists only the Pi 1-4), and the
## empty `__overrides__` is gone. The vendor kernel builds every module it
## needs (CONFIG_SND_SOC_TLV320AIC3X_I2C, SND_SIMPLE_CARD,
## SND_BCM2835_SOC_I2S, all =m, read from worker1's /proc/config.gz).
##
## NixOS merges the overlay (compiled below with dtc) into the generation's DTBs (hardware.deviceTree),
## and nixos-raspberrypi's kernel boot installs those
## (useGenerationDeviceTree, true by default with bootloader = "kernel"), so
## no `dtoverlay=` line in config.txt is needed.
{ config, lib, pkgs, ... }:
let
  # alsa-utils from PLAIN nixpkgs (same revision), not from nixos-raspberrypi's
  # package set. That set swaps ffmpeg for ffmpeg-rpi, so alsa-utils' plugins
  # (alsa-plugins links ffmpeg) are no longer in cache.nixos.org: building the
  # image on bob then compiled ffmpeg-rpi and SDL 3 under emulation, and SDL's
  # testprocess fails under qemu (2026-11-04, after 9 h). Plain nixpkgs' copy
  # is downloaded ready-made; a mixer and arecord need nothing from the Pi's ffmpeg.
  alsa-utils = (import pkgs.path { inherit (pkgs.stdenv.hostPlatform) system; }).alsa-utils;
  # Compiled here with dtc, not through `dtsText`: NixOS compiles dtsText
  # with the kernel's `dev` output on the include path, and that output is in
  # no cache (worker1/worker2 have the same kernel but never needed it), so
  # it rebuilt the whole kernel under emulation on bob (2026-11-04). This
  # overlay includes nothing.
  dtbo = pkgs.runCommand "respeaker-2mic-v2_0.dtbo" {
    nativeBuildInputs = [ pkgs.buildPackages.dtc ];
    dts = ''
        /dts-v1/;
        /plugin/;

        / {
          compatible = "brcm,bcm2712";

          fragment@0 {
            target-path = "/";
            __overlay__ {
              hardware = "reSpeaker V2.0";
            };
          };

          fragment@1 {
            target-path = "/";
            __overlay__ {
              tlv320aic3104_mclk: tlv320aic3104_mclk {
                #clock-cells = <0>;
                compatible = "fixed-clock";
                clock-frequency = <24576000>;
              };
            };
          };

          fragment@2 {
            target = <&i2c1>;
            __overlay__ {
              #address-cells = <1>;
              #size-cells = <0>;
              status = "okay";

              tlv320aic3104: tlv320aic3104@18 {
                #sound-dai-cells = <0>;
                compatible = "ti,tlv320aic3104";
                reg = <0x18>;
                ai3x-micbias-vg = <2>; /* MICBIAS 2.5 V */
              };
            };
          };

          fragment@3 {
            target = <&i2s_clk_consumer>;
            __overlay__ {
              status = "okay";
            };
          };

          fragment@4 {
            target = <&sound>;
            __overlay__ {
              compatible = "simple-audio-card";
              simple-audio-card,format = "i2s";
              simple-audio-card,name = "seeed2micvoicec";
              i2s-controller = <&i2s_clk_consumer>;
              status = "okay";

              simple-audio-card,widgets =
                "Headphone", "Headphone Jack",
                "Line", "Line In";
              simple-audio-card,routing =
                "Headphone Jack", "HPLOUT",
                "Headphone Jack", "HPROUT",
                "LINE1L", "Line In",
                "LINE1R", "Line In";

              simple-audio-card,bitclock-cp-1 = <&sound_master>;
              simple-audio-card,frame-cp-1 = <&sound_master>;

              simple-audio-card,cpu {
                sound-dai = <&i2s_clk_consumer>;
              };
              sound_master: simple-audio-card,codec {
                #sound-dai-cells = <0>;
                sound-dai = <&tlv320aic3104>;
                clocks = <&tlv320aic3104_mclk>;
                clock-names = "mclk";
              };
            };
          };
        };
    '';
    passAsFile = [ "dts" ];
  } ''
    dtc -@ -I dts -O dtb -o "$out" "$dtsPath"
  '';
in
{
  # arecord/aplay/amixer: to test the card and set its mixer by hand.
  environment.systemPackages = [ alsa-utils ];

  # The ADC high-pass filter is OFF at power-up: capture starts clipped and
  # drifts at ~2 Hz (mic bias settling, DC), seen on aria on 2026-10-31.
  # 0.0045 x Fs (72 Hz at 16 kHz) removes it and leaves voice alone. By card
  # id: card numbers move between boots.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="sound", KERNEL=="controlC*", ATTRS{id}=="seeed2micvoicec", RUN+="${alsa-utils}/bin/amixer -q -c %n sset 'ADC HPF Cut-off' '0.0045xFs','0.0045xFs'"
  '';

  hardware.deviceTree.overlays = [
    {
      name = "respeaker-2mic-v2_0";
      filter = "bcm2712-rpi-5-b.dtb";
      dtboFile = dtbo;
    }
  ];
}
