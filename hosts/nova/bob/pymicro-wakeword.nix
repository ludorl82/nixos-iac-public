## « Ok Bob » on aria (2026-11-02): the Python runtime of microWakeWord, the
## engine the Voice PE run on their chip, so aria reuses the very model trained
## for them in July (./ok_bob, Google Cloud TTS fr-CA voices) instead of a new
## one. Neither package is in nixpkgs.
##   - pymicro-features: the audio front end (spectrogram features), a small
##     C++ extension, built here from its sdist;
##   - pymicro-wakeword: the wheel PyPI ships for aarch64, because it bundles
##     libtensorflowlite_c.so (building TensorFlow Lite here is not worth it),
##     patched to find libstdc++. Both from OHF-Voice (Open Home Foundation),
##     Apache-2.0, pinned by hash.
{ python3Packages, fetchurl, autoPatchelfHook, stdenv }:
let
  pymicro-features = python3Packages.buildPythonPackage {
    pname = "pymicro-features";
    version = "2.0.2";
    pyproject = true;
    src = fetchurl {
      url = "https://files.pythonhosted.org/packages/39/46/328092b4df890385594cf3d3e6015da72d77f63c58d3057276ac2353e891/pymicro_features-2.0.2.tar.gz";
      hash = "sha256-DQvteEPseLbO2C0aLc3etP5d9hs6+AooHQhoyOJ5xyc=";
    };
    build-system = with python3Packages; [ setuptools wheel ];
    pythonImportsCheck = [ "pymicro_features" ];
  };
in
python3Packages.buildPythonPackage {
  pname = "pymicro-wakeword";
  version = "2.5.0";
  format = "wheel";
  src = fetchurl {
    url = "https://files.pythonhosted.org/packages/61/c2/764792cf610550c6e8dc06cc7ece77c0a3020054c029c907c2bbdda526f3/pymicro_wakeword-2.5.0-py3-none-manylinux_2_35_aarch64.whl";
    hash = "sha256-bHW3fJNu/Rm4w1oJTLfj/b1OvND2NjWghRzlkZkIKfI=";
  };
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dependencies = [ pymicro-features python3Packages.numpy ];
  pythonImportsCheck = [ "pymicro_wakeword" ];
}
