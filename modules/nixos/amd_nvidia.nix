# modules/nixos/amd_nvidia.nix
{ config, lib, pkgs, ... }:
{
  boot.kernelParams = [
    "nvidia-drm.modeset=1"
    # amd_pstate 在此 BIOS 不可用（_CPC object not present），会回落到
    # acpi-cpufreq；睿频由 optimize.nix 的 cpufreq/boost=1 控制，无需此参数。
    # "initcall_blacklist=acpi_cpufreq_init"
  ];
  
  services = {
    xserver = {
      videoDrivers = [ "nvidia" ];
    };
  };

  hardware = {
    nvidia = {
      modesetting.enable = true;
      nvidiaSettings = true;
      powerManagement = {
        enable = true;
        finegrained = false;
      };
      open = false;
      # package = config.boot.kernelPackages.nvidiaPackages.stable;
      package = config.boot.kernelPackages.nvidia_x11;
    };
  };

  environment.etc = {
    "nvidia/nvidia-application-profiles-rc.d/50-driftwm-fix.json" = {
      text = ''
        {
          "rules": [
            {
              "pattern": {
                "feature": "procname",
                "matches": "driftwm"
              },
              "profile": "Limit Free Buffer Pool On Wayland Compositors"
            }
          ],
          "profiles": [
            {
              "name": "Limit Free Buffer Pool On Wayland Compositors",
              "settings": [
                {
                  "key": "GLVidHeapReuseRatio",
                  "value": 0
                }
              ]
            }
          ]
        }
      '';
    };
  };  
}
