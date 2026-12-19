## The LiveKit client SDK (`livekit`, the realtime part; not in nixpkgs):
## the wheel PyPI ships for aarch64, its native core (liblivekit_ffi.so,
## Rust + WebRTC) patched to find libgcc_s. Same version as the agent's pod
## (k3s-iac bob-livekit/requirements.txt), so client and server agree.
## Only its synthetic audio is used (AudioSource, AudioStream, the
## AudioProcessingModule): its own device module (PlatformAudio) speaks
## PulseAudio only on Linux (./aria_bob.py).
{ python3Packages, fetchurl, autoPatchelfHook, stdenv }:
python3Packages.buildPythonPackage {
  pname = "livekit";
  version = "1.1.20";
  format = "wheel";
  src = fetchurl {
    url = "https://files.pythonhosted.org/packages/75/55/dd84369c741eb04a8ca92f7c586f6d24aa0491d4bcb81fa275d91568681c/livekit-1.1.20-py3-none-manylinux_2_28_aarch64.whl";
    hash = "sha256-wppflmgG25YaBgfKji5JV+aQC71EcQ9fYYsoQEO+WEw=";
  };
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dependencies = with python3Packages; [ protobuf types-protobuf aiofiles numpy ];
  pythonImportsCheck = [ "livekit.rtc" ];
}
