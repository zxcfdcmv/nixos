{ ... }:
{
  imports = [
    ./common.nix
    ./agents/opencode.nix
    ./agents/jcode.nix
    ./services/opencode2api.nix
    ./services/cliproxyapi.nix
    ./services/cf-routes.nix
  ];
}
