{ pkgs, userSettings, ... }:
{
  programs.nh = {
    enable = true;
    flake = "${userSettings.dotfilesDir}";
    clean = {
      enable = true;
      dates = "weekly";
      extraArgs = "--keep 3";
    };
  };
}
