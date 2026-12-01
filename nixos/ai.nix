{
  lib,
  pkgs,
  ...
}:

{
  imports = [ ./backups.nix ];

  services.ollama = {
    enable = true;
    host = "0.0.0.0";
    # Temporary (2026-11-29): ollama 0.40.18's CUDA 13 build includes nvml.h, but nixpkgs'
    # merged CUDA toolkit for it leaves out cuda_nvml_dev ("fatal error: nvml.h: No such file").
    # The guard skips this once nixpkgs adds it; drop the override then.
    package = pkgs.ollama-cuda.overrideAttrs (old: {
      buildInputs =
        (old.buildInputs or [ ])
        ++ lib.optional (
          lib.versionAtLeast old.version "0.40.18"
          && !(lib.elem pkgs.cudaPackages.cuda_nvml_dev (old.buildInputs or [ ]))
        ) pkgs.cudaPackages.cuda_nvml_dev;
    });
    # Pulled at every start if missing (Karakeep's gemma2:2b and llava were pulled by hand).
    # qwen3:4b-instruct: Home Assistant's fallback conversation agent (no thinking mode, so
    # spoken answers come fast). Needs tool calling for Assist to control devices, which
    # gemma2 lacks; ~3 GB of VRAM on the 1660 Ti next to Whisper.
    loadModels = [ "qwen3:4b-instruct" ];
    # Unload idle models after 5 minutes so games on the TV session get the 1660 Ti's 6 GB
    # of VRAM back. Home Assistant's Ollama integration must not send keep_alive -1 either,
    # or it overrides this.
    environmentVariables.OLLAMA_KEEP_ALIVE = "5m";
  };

  services.open-webui = {
    enable = true;
    host = "0.0.0.0";
    port = 8083;
  };

  # Tailnet only: Karakeep and Open WebUI reach Ollama on localhost,
  # everything else (including Home Assistant) goes over Tailscale
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    11434 # Ollama
    8083 # Open WebUI
  ];

  # Chats, users and uploads. Ollama's models can be pulled again, so they're left out.
  # DynamicUser: /var/lib/open-webui is a symlink into /var/lib/private.
  backups.paths = [ "/var/lib/private/open-webui" ];
  # Downloaded embedding and Whisper models (~2 GB), fetched again when missing
  backups.exclude = [
    "/var/lib/private/open-webui/hf_home"
    "/var/lib/private/open-webui/transformers_home"
    "/var/lib/private/open-webui/data/cache"
  ];
}
