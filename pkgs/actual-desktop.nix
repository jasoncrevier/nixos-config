{
  lib,
  appimageTools,
  fetchurl,
  makeWrapper,
}:

# Actual Budget desktop app, from the upstream AppImage.
# nixpkgs only has the server (`actual-server`); building the Electron client
# from source would also mean rebuilding better-sqlite3 against nixpkgs'
# Electron, so the prebuilt AppImage is used instead.
#
# The sync server URL is set inside the app (start screen > "Configure server",
# or Settings > Server), so nothing here needs to change when the server moves.

let
  pname = "actual-desktop";
  version = "26.12.0";

  src = fetchurl {
    url = "https://github.com/actualbudget/actual/releases/download/v${version}/Actual-linux-x86_64.AppImage";
    hash = "sha256-m6w9qasvkhqSVc+rGsMQ+2sww6iGSPM+XN1KKbB4jf0=";
  };

  appimageContents = appimageTools.extractType2 { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  extraInstallCommands = ''
    install -Dm444 ${appimageContents}/actual.desktop $out/share/applications/actual-desktop.desktop
    substituteInPlace $out/share/applications/actual-desktop.desktop \
      --replace-fail 'Exec=AppRun --no-sandbox %U' 'Exec=actual-desktop %U'
    cp -r ${appimageContents}/usr/share/icons $out/share/

    # Run natively on Wayland when NIXOS_OZONE_WL is set, like nixpkgs' Electron apps.
    # Same colour fix as VS Code and Claude Desktop: skip Chromium's Wayland colour management.
    source "${makeWrapper}/nix-support/setup-hook"
    wrapProgram $out/bin/actual-desktop \
      --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations --enable-wayland-ime=true}}" \
      --add-flags "--disable-features=WaylandWpColorManagerV1"
  '';

  meta = {
    description = "Super fast privacy-focused app for managing your finances (desktop client)";
    homepage = "https://actualbudget.org/";
    changelog = "https://actualbudget.org/docs/releases";
    downloadPage = "https://github.com/actualbudget/actual/releases";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "actual-desktop";
    platforms = [ "x86_64-linux" ];
  };
}
