{
  description = "NixOS configuration";
  inputs = {
    nixpkgs.url = "git+https://mirrors.nju.edu.cn/git/nixpkgs.git?ref=nixos-unstable&shallow=1";
    home-manager = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/nix-community/home-manager/?rev=e2161c597c8ffcb518c28dd47bbd16db28a7cc9c&shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    stylix = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/danth/stylix/?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-flatpak = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/gmodena/nix-flatpak?shallow=1";
    };
    nix-cachyos-kernel = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/xddxdd/nix-cachyos-kernel.git?rev=bd6bee82c917133a4992ed83e11306806a46a274&shallow=1";
      # 锁定到 lantian 已缓存的版本与对应 nixpkgs，避免切换时重编内核和 Rust 工具链。
      inputs.nixpkgs.url = "https://gh.wha1e.dpdns.org/https://github.com/NixOS/nixpkgs/archive/3584e7fe41e00d8de92772dde2fd18ea69eb3696.tar.gz";
    };
    disko = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/nix-community/disko?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    steam-config-nix = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/different-name/steam-config-nix?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Linux 原生 mod 管理器（巫师3 等），上游自带 flake
    amethyst = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/ChrisDKN/Amethyst-Mod-Manager?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    obsidian-extensions = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/karaolidis/nix-obsidian-extensions?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    driftwm = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/malbiruk/driftwm?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    mark-shot = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/jswysnemc/mark-shot?rev=d127e1c800e6d54379a7ed1511efd8e5bb159273&shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nixpkgs 里 helix 停在 25.07.1（上游最新 release），master 的新功能只能跟主干。
    # 上游 CI 每个 master commit 都推 helix.cachix.org；follows 会改变构建哈希导致缓存失效，所以不能加。
    helix = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/helix-editor/helix?shallow=1";
    };

    agent-skills = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/Kyure-A/agent-skills-nix?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    anthropic-skills = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/anthropics/skills?shallow=1";
      flake = false;
    };
    find-skills = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/vercel-labs/skills?shallow=1";
      flake = false;
    };
    mattpocock-skills = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/mattpocock/skills?shallow=1";
      flake = false;
    };
    agent-browser = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/vercel-labs/agent-browser?shallow=1";
      flake = false;
    };
    himalaya-tui = {
      url = "git+https://gh.wha1e.dpdns.org/https://github.com/pimalaya/himalaya-tui?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.url = "git+https://gh.wha1e.dpdns.org/https://github.com/nix-community/fenix?ref=monthly&shallow=1";
      inputs.fenix.inputs.nixpkgs.follows = "nixpkgs";
      inputs.pimalaya.url = "git+https://gh.wha1e.dpdns.org/https://github.com/pimalaya/nix?shallow=1";
    };
  };

  outputs = inputs@{ self, nixpkgs, home-manager, ... }:
    let
      proxySettings = {
        githubProxy = "https://gh.wha1e.dpdns.org";
      };
      baseUserSettings = {
        username = "zxcfdcmv";
        email = "zxcfdcmv@foxmail.com";
        dotfilesDir = "/home/zxcfdcmv/nixos";
        account_id = "4d1d805f3220db22010d364de7ae8343";
        gateway = "ai-router";
        inherit (proxySettings) githubProxy;
      };
      system = "x86_64-linux";
      hostNames = builtins.attrNames (
        nixpkgs.lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./hosts)
      );
      mkHost = hostName:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit inputs;
            inherit (inputs) stylix nix-flatpak nix-cachyos-kernel obsidian-extensions driftwm;
            userSettings = baseUserSettings // { inherit hostName; };
          };
          modules = [
            {
              nixpkgs.overlays = [
                inputs.obsidian-extensions.overlays.default
              ];
            }
            (./hosts + "/${hostName}/default.nix")
            inputs.disko.nixosModules.disko
            home-manager.nixosModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "backup";
                users.${baseUserSettings.username} = {
                  imports = [
                    (./hosts + "/${hostName}/home.nix")
                  ];
                };
                extraSpecialArgs = {
                  inherit inputs;
                  inherit (inputs) steam-config-nix mark-shot;
                  userSettings = baseUserSettings // { inherit hostName; };
                };
              };
            }
          ];
        };
    in
    {
      nixosConfigurations = nixpkgs.lib.genAttrs hostNames mkHost;
      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt;
    };
}
