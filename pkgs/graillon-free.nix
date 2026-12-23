{
  lib,
  stdenv,
  fetchzip,
  autoPatchelfHook,
  libx11,
}:

# Graillon 3 Free (Auburn Sounds): pitch correction / autotune, prebuilt native Linux CLAP and VST3.
# Update: take the version from https://www.auburnsounds.com/products/Graillon.html,
# set hash = "", build, and paste the reported hash.
stdenv.mkDerivation (finalAttrs: {
  pname = "graillon-free";
  version = "3.2";

  src = fetchzip {
    url = "https://www.auburnsounds.com/downloads/Graillon-FREE-${finalAttrs.version}.zip";
    hash = "sha256-qM8Ydhbc5nuv9BD6QbGELv+CQt5Vprsxu/7O97TkpsY=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [
    libx11
    stdenv.cc.cc.lib # libgcc_s
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib/{clap,vst3}
    cp Linux/Linux-64b-CLAP-FREE/*.clap $out/lib/clap/
    cp -r Linux/Linux-64b-VST3-FREE/*.vst3 $out/lib/vst3/

    runHook postInstall
  '';

  meta = {
    description = "Pitch correction and voice changer plugin (free edition, CLAP and VST3)";
    homepage = "https://www.auburnsounds.com/products/Graillon.html";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
  };
})
