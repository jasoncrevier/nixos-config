{
  lib,
  stdenv,
  fetchzip,
  autoPatchelfHook,
  makeWrapper,
  copyDesktopItems,
  makeDesktopItem,
  gtk3,
  glib,
  alsa-lib,
  libjack2,
  libglvnd,
  openssl,
  libpng,
  libx11,
  libxcb,
  wayland,
  libxkbcommon,
  libxcursor,
  libxi,
  libxrandr,
  libxinerama,
  libxext,
  libxrender,
  libxxf86vm,
  libdecor,
  vulkan-loader,
  webkitgtk_4_1,
}:

# Koala Sampler (elf audio): prebuilt x86_64 Linux release.
# Update: read the "linux" entry of https://dev.koalasampler.com/builds-manifest.json,
# set version/build/commit below, set hash = "", build, and paste the reported hash.
stdenv.mkDerivation (finalAttrs: {
  pname = "koala-sampler";
  version = "2.0.35";
  build = "2";
  commit = "c57777e";

  src = fetchzip {
    url = "https://cdn.koalasampler.com/builds/koala-linux-x86_64-${finalAttrs.version}-${finalAttrs.build}-${finalAttrs.commit}.zip";
    hash = "sha256-6Zr1GdKzsuiDo2WJZtUoY/SbHjRgD6gGLQufY/PQ8jo=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    copyDesktopItems
  ];

  buildInputs = [
    stdenv.cc.cc.lib
    gtk3
    glib
    alsa-lib
    libjack2
    libglvnd
    openssl
    libpng
    libx11
    libxcb
    wayland
  ];

  # Not in DT_NEEDED: the app and both plugins dlopen these (GL, X11/Wayland windowing,
  # webview). appendRunpaths covers the plugin .so files too; runtimeDependencies would
  # only reach the executables.
  appendRunpaths = map (p: "${lib.getLib p}/lib") [
    libglvnd
    libxkbcommon
    libx11
    libxcursor
    libxi
    libxrandr
    libxinerama
    libxext
    libxrender
    libxxf86vm
    libdecor
    wayland
    vulkan-loader
    webkitgtk_4_1
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    # Koala finds data/ relative to /proc/self/exe, so keep the release layout together.
    mkdir -p $out/opt/koala $out/bin $out/lib
    cp -r bin data $out/opt/koala/
    chmod +x $out/opt/koala/bin/Koala

    # Basics pack: the app reads it from ~/.local/share/Koala/packs, not from here.
    # Expose it at a stable path so home-manager can link it into place.
    mkdir -p $out/share/koala-sampler/packs
    mv $out/opt/koala/data/packs/Basics-*.kpk $out/share/koala-sampler/packs/

    # Plugins: standard prefixes, so ~/.vst3 / ~/.clap links or VST3_PATH/CLAP_PATH can use them.
    cp -r vst3 $out/lib/vst3
    cp -r clap $out/lib/clap

    makeWrapper $out/opt/koala/bin/Koala $out/bin/koala

    install -Dm644 share/com.elf_audio.Koala.png \
      $out/share/icons/hicolor/512x512/apps/com.elf_audio.Koala.png

    runHook postInstall
  '';

  desktopItems = [
    (makeDesktopItem {
      name = "com.elf_audio.Koala";
      desktopName = "Koala Sampler";
      genericName = "Sampler";
      comment = "Pocket-sized sampler and beatmaking workstation";
      exec = "koala";
      icon = "com.elf_audio.Koala";
      categories = [
        "AudioVideo"
        "Audio"
        "Music"
      ];
      keywords = [
        "sampler"
        "music"
        "beats"
        "audio"
        "koala"
      ];
      startupWMClass = "com.elf_audio.Koala";
      startupNotify = false;
    })
  ];

  meta = {
    description = "Sampler and beatmaking workstation (standalone app plus CLAP/VST3 plugins)";
    homepage = "https://koalasampler.com";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "koala";
  };
})
