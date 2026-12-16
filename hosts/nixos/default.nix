{ config, lib, pkgs, ... }:
{
  imports =
    [
      ./hardware-configuration.nix
      ./../../modules/disko.nix
      ./../../modules/nixos/optimize.nix
      ./../../modules/nixos/amd_nvidia.nix
      ./../../modules/nixos/default.nix
      ./../../modules/nixos/driftwm.nix
      ./../../modules/nixos/vxwm.nix
      # ./../../modules/nixos/sunshine.nix
      ./../../modules/nixos/proxy.nix
      ./../../modules/nixos/tailscale.nix
      ./../../modules/nixos/stylix.nix
      ./../../modules/nixos/steam.nix
      # ./../../modules/nixos/flatpak.nix
      ./../../modules/nixos/k3s.nix
      ./../../modules/nixos/nh.nix
      ./../../modules/nixos/edge.nix
      ./../../modules/nixos/todesk.nix
      ./../../modules/nixos/easytier.nix
    ];

  nixpkgs = {
    config = {
      allowUnfree = true;
      # permittedInsecurePackages = [
      #   "openssl-1.1.1w"
      # ];      

      problems.handlers = {
        "gtk+".broken = "warn";
      };
    };
  };

  boot = {
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
      timeout = 1;
    };
  };

  systemd.services.NetworkManager-wait-online.enable = false;
  services = {
    btrfs.autoScrub.enable = true;
    fstrim.enable = true;
  };

  time.timeZone = "Asia/Shanghai";
  i18n = {
    defaultLocale = "zh_CN.UTF-8";
    # extraLocaleSettings = {
    #   LC_MESSAGES = "en_US.UTF-8";
    #   LC_ADDRESS = "zh_CN.UTF-8";
    #   LC_IDENTIFICATION = "zh_CN.UTF-8";
    #   LC_MEASUREMENT = "zh_CN.UTF-8";
    #   LC_MONETARY = "zh_CN.UTF-8";
    #   LC_NAME = "zh_CN.UTF-8";
    #   LC_NUMERIC = "zh_CN.UTF-8";
    #   LC_PAPER = "zh_CN.UTF-8";
    #   LC_TELEPHONE = "zh_CN.UTF-8";
    #   LC_TIME = "zh_CN.UTF-8";
    # };
  };

  hardware = {
    graphics = {
      enable = true;
      enable32Bit = true;
    };
    bluetooth = {
      enable = true;      
      powerOnBoot = false;
    };
    uinput.enable = true;
  };

  nix = {
    settings = {
      trusted-users = [ "zxcfdcmv" ];
      builders-use-substitutes = true;
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = false;
      download-buffer-size = 67108864;
      http-connections = 16;
      connect-timeout = 5;
      stalled-download-timeout = 30;
      max-substitution-jobs = 16;
      fallback = true;
      narinfo-cache-negative-ttl = 3600;
      substituters = [
        "https://mirror.nju.edu.cn/nix-channels/store"
        "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store"
        "https://mirrors.bfsu.edu.cn/nix-channels/store"
        "https://mirrors.ustc.edu.cn/nix-channels/store"
        "https://cache.nixos.org"
        "https://cache.lantian.pub/lantian"
      ];
      extra-substituters = [ "https://helix.cachix.org" ];
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
      ];
      extra-trusted-public-keys = [
        "helix.cachix.org-1:ejp9KQpR1FBI2onstMQ34yogDm4OgU2ru6lIwPvuCVs="
      ];
    };
    extraOptions = "";
    optimise.automatic = true;
  };

  security = {
    sudo = {
      enable = true;
      wheelNeedsPassword = false;
    };
    rtkit.enable = true;
  };

  system.stateVersion = "25.11";
}

