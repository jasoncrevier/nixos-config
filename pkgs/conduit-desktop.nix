{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  wrapGAppsHook3,
  gtk3,
  glib,
  glib-networking,
  libsoup_3,
  webkitgtk_4_1,
  libxcb,
  libxkbcommon,
  libglvnd,
  vulkan-loader,
  wayland,
  xdg-utils,
}:

# Conduit: desktop client for Open WebUI, from the upstream .deb. Building it from source
# would need Rust with a vendored GPUI plus a Flutter/Dart workspace for its daemon.
#
# The server address is set inside the app on first start. The app says when there is a new
# version but doesn't install it. Update: set version to the newest desktop-v* release on
# https://github.com/cogwheel0/conduit/releases, set hash = "", build, and paste the reported hash.
stdenv.mkDerivation (finalAttrs: {
  pname = "conduit-desktop";
  version = "0.3.5";

  src = fetchurl {
    url = "https://github.com/cogwheel0/conduit/releases/download/desktop-v${finalAttrs.version}/conduit-desktop_${finalAttrs.version}-1_amd64.deb";
    hash = "sha256-VbjjIgGatN/sCLPtj28M7JUeL1ssSxALTqyzOyHfA9w=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    stdenv.cc.cc.lib
    gtk3
    glib
    glib-networking # TLS for the web views
    libsoup_3
    webkitgtk_4_1
    libxcb
    libxkbcommon
  ];

  # Not in DT_NEEDED: the renderer dlopens these
  runtimeDependencies = map lib.getLib [
    libglvnd
    vulkan-loader
    wayland
  ];

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontWrapGApps = true; # wrapped by hand below
  dontAutoPatchelf = true; # only the two executables, see postFixup

  installPhase = ''
    runHook preInstall

    # The app looks for conduitd/ beside its own binary, so keep the release layout together.
    mkdir -p $out/lib $out/share
    cp -r usr/lib/conduit $out/lib/
    cp -r usr/share/applications usr/share/icons $out/share/

    substituteInPlace $out/share/applications/conduit-desktop.desktop \
      --replace-fail 'Exec=/usr/bin/conduit-desktop' 'Exec=conduit-desktop'

    runHook postInstall
  '';

  # conduitd's lib/ stays as released: Dart writes libdartaotconduitd.so itself, and
  # patchelf could break it. Neither library there needs anything beyond glibc.
  postFixup = ''
    autoPatchelf $out/lib/conduit/conduit-desktop $out/lib/conduit/conduitd/bin

    makeWrapper $out/lib/conduit/conduit-desktop $out/bin/conduit-desktop \
      "''${gappsWrapperArgs[@]}" \
      --suffix PATH : ${lib.makeBinPath [ xdg-utils ]}
  '';

  meta = {
    description = "Native desktop client for Open WebUI";
    homepage = "https://github.com/cogwheel0/conduit";
    changelog = "https://github.com/cogwheel0/conduit/releases/tag/desktop-v${finalAttrs.version}";
    license = lib.licenses.gpl3Only;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "conduit-desktop";
  };
})
