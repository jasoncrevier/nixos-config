{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:

{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  boot = {
    initrd = {
      availableKernelModules = [
        "nvme"
        "xhci_pci"
        "ahci"
        "usb_storage"
        "usbhid"
        "sd_mod"
      ];
      kernelModules = [ ];
    };
    kernelModules = [ ];
    extraModulePackages = [ ];
  };

  fileSystems = {

    "/mnt/Games_HDD" = {
      device = "/dev/disk/by-uuid/8575ae67-7e62-4f00-bb00-63022d128831";
      fsType = "ext4";
      options = [
        "nofail"
        "x-systemd.device-timeout=5s"
      ];
    };

    "/mnt/Main_storage" = {
      device = "/dev/disk/by-uuid/c765f3f4-c218-4baa-ab51-20edd0b67454";
      fsType = "ext4";
      options = [
        "nofail"
        "x-systemd.device-timeout=5s"
      ];
    };

    # homelab-mcp's private store: the 440 GB SSD moved from office on 2026-12-31
    "/var/lib/homelab-mcp-store" = {
      device = "/dev/disk/by-uuid/6d20d237-a5db-4cc4-aed4-bd75affac80c";
      fsType = "ext4";
      options = [
        "noatime"
        "nofail"
        "x-systemd.device-timeout=10"
      ];
    };

    "/" = {
      device = "/dev/disk/by-uuid/de2dde35-8114-41e6-bd6e-b848b5bfe7a3";
      fsType = "ext4";
    };

    "/boot" = {
      device = "/dev/disk/by-uuid/4733-716E";
      fsType = "vfat";
      options = [
        "fmask=0077"
        "dmask=0077"
      ];
    };

  };

  swapDevices = [
    {
      device = "/swapfile";
      size = 16 * 1024; # 16GB
    }
  ];

  networking.useDHCP = lib.mkDefault true;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
