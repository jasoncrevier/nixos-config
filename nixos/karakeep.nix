# Enable Karakeep

{ config, ... }:

let
  karakeep_env = config.sops.secrets.karakeep_env.path;
in
{
  imports = [ ./backups.nix ];

  sops.secrets.karakeep_env.owner = "karakeep";

  # nixpkgs 2026-12-26 marks pnpm 11.27.0 insecure (CVE-2026-151531/-151532), but Karakeep's
  # package still pins it, so nix-server stopped evaluating (Dec 27 fleet-update). pnpm only
  # runs at build time, to build Karakeep from its locked dependencies; nothing runs it later.
  # Remove once nixpkgs' Karakeep moves to a newer pnpm.
  nixpkgs.config.permittedInsecurePackages = [ "pnpm-11.27.0" ];

  services.karakeep = {
    enable = true;
    environmentFile = karakeep_env;
    extraEnvironment = {
      PORT = "3030";
      DISABLE_SIGNUPS = "true";
      OPENAI_API_KEY = "ollama";
      OPENAI_BASE_URL = "http://127.0.0.1:11434/v1";
      INFERENCE_TEXT_MODEL = "gemma2:2b";
      INFERENCE_IMAGE_MODEL = "llava";
      SEARCH_JOB_TIMEOUT_SEC = "300";
    };
  };

  networking.firewall.allowedTCPPorts = [ 3030 ];

  # Bookmarks (db.db) and saved pages/screenshots (assets)
  backups.paths = [ "/var/lib/karakeep" ];
}
