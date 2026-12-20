{ config, lib, pkgs, userSettings, ... }:

let
  witchfire = pkgs.fetchzip {
    url = "${userSettings.githubProxy}/https://github.com/zxcfdcmv/nixos/releases/download/re4/witchfire.zip";
    sha256 = "sha256-PFzk9O5AZyGfLLIY8wpiXJ0iqLwz0KWndHt61FM+y6s=";
    stripRoot = false;
  };
in
{
  programs = {
    steam = {
      enable = true;
      remotePlay.openFirewall = true;
      dedicatedServer.openFirewall = true;
      localNetworkGameTransfers.openFirewall = true;
      extraCompatPackages = with pkgs; [
        proton-ge-bin
      ];
    };
    gamescope = {
      enable = true;
      capSysNice = true;
    };
    gamemode.enable = true;
    gamemode.settings = {
      general = {
        renice = 10;
      };
    };
  };

  # DRG 插帧依赖 Steam 里 Lossless Scaling 的 lsfg-vk 分支（lsfg-vk.dll）。
  environment.systemPackages = with pkgs; [
    lsfg-vk
    lsfg-vk-ui
  ];

  home-manager.users.${userSettings.username} = { config, lib, steam-config-nix, ...}: {
    imports = [
      steam-config-nix.homeModules.default
      ../games/tf2.nix
      ../games/re4.nix
      ../games/pzopt.nix
    ];

    programs.steam.config = {
      enable = true;
      onSteamRunning = "close";
      defaultCompatTool = "GE-Proton";
      # 全局给每个 app 注入 gamemode，无需逐个手写 wrappers。
      apps =
        let
          gamemode = lib.getExe' pkgs.gamemode "gamemoderun";
          drgTaskset = pkgs.writeShellScriptBin "drg-taskset" ''
            exec ${pkgs.util-linux}/bin/taskset -c 0,2,4,6,8,10,12,14 "$@"
          '';
        in
        lib.mapAttrs (_: app: app // {
          wrappers = (app.wrappers or [ ]) ++ [ gamemode ];
        }) {
        "548430" = {
          name = "deep-rock-galactic";
          env = {
            "PROTON_ENABLE_WAYLAND" = "1";
            # 4800H 两个 CCX 各 4 核；屏蔽 SMT 与跨 CCX 调度，避免 UE4 按 16 线程狂开 worker。
            "WINE_CPU_TOPOLOGY" = "8:0,2,4,6,8,10,12,14";
            "DISABLE_LSFGVK" = "1";
          };
          args = [
            "-disablemodding"
            "-dx12"
            "-nojoy"
            "-notexturestreaming"
          ];
          wrappers = [ drgTaskset ];
        };
        "108600" = {
          name = "project-zomboid";
          env = {
            "ENABLE_VULKAN_OPENGL_INTEROP" = "1";
            "__GL_VARY_REFRESH_RATE" = "0";
            "__NV_PRIME_RENDER_OFFLOAD" = "1";
            "__GLX_VENDOR_LIBRARY_NAME" = "nvidia";
            # Steam Runtime 默认注入 LC_ALL=C，JVM 会退化成 ASCII 编码，
            # 导致含中文的 mod 路径无法解析、连接服务器时贴图加载为 null。
            "LC_ALL" = "zh_CN.UTF-8";
            "LANG" = "zh_CN.UTF-8";
          };
          args = [
            # 两个 -javaagent 都须在 `--` 前才进 JVM。
            "-javaagent:pzopt/agent/pzopt-agent.jar"
            "-javaagent:ZombieBuddy.jar"
            "--"
          ];
        };
        "550" = {
          name = "left-4-dead-2";
          env = {
            "STEAM_COMPAT_RUNTIME_SDL2" = "1";
            "__GL_SHADER_DISK_CACHE" = "1";
            "__GL_SHADER_DISK_CACHE_SKIP_CLEANUP" = "1";
            "__GL_THREADED_OPTIMIZATIONS" = "1";
          };
          args = [
            "-windowed"
            "-w" "800"
            "-h" "600"
            "-noborder"
            "-vulkan"
            "-language" "schinese"
            "+cc_lang" "schinese"
            "-lv"
            "-novid"
            "-nojoy"
            "-useallavailablecores"
            "-noaafonts"
            "-high"
            "-console"
            "-noipx"
            "-nohltv"
          ];
        };
        "730" = {
          name = "Counter-Strike 2";
          env = {
            "SDL_VIDEO_DRIVER" = "wayland";
            "vblank_mode" = "0";
            "__GL_SYNC_TO_VBLANK" = "0";
          };
          args = [
            "-novid"
            "-nojoy"
            "-console"
            "-high"
            "-vulkan"
            "+fps_max" "300"
            "+engine_low_latency_sleep_after_client_tick" "true"
            "+exec" "autoexec.cfg"
          ];
        };
      };
    };

    home.file = {
      # l4d2
      ".local/share/Steam/steamapps/common/Left 4 Dead 2/left4dead2/cfg/autoexec.cfg".source = ../../assets/games/l4d2/autoexec.cfg;
      ".local/share/Steam/steamapps/common/Left 4 Dead 2/left4dead2/ems/lxc/inspect_weapon/settings.txt".source = ../../assets/games/l4d2/inspect_settings.txt;

      ".local/share/Steam/steamapps/common/Witchfire/Witchfire/Content/Paks/" = {
        source = "${witchfire}";
        recursive = true;
      };

      # cs2
      ".local/share/Steam/steamapps/common/Counter-Strike Global Offensive/game/csgo/cfg/autoexec.cfg".source = ../../assets/games/cs2/autoexec.cfg;
      ".local/share/Steam/steamapps/common/Counter-Strike Global Offensive/game/csgo/cfg/practicemode.cfg".source = ../../assets/games/cs2/practicemode.cfg;
      ".local/share/Steam/steamapps/common/Counter-Strike Global Offensive/game/csgo/cfg/practicemode_off.cfg".source = ../../assets/games/cs2/practicemode_off.cfg;
      ".local/share/Steam/steamapps/common/Counter-Strike Global Offensive/game/csgo/cfg/jumpthrow.cfg".source = ../../assets/games/cs2/jumpthrow.cfg;

      # Proton 容器只挂载 HOME，隐式层放这里容器内 Vulkan loader 才看得到。
      ".local/share/vulkan/implicit_layer.d/VkLayer_LSFGVK_frame_generation.json".source =
        "${pkgs.lsfg-vk}/share/vulkan/implicit_layer.d/VkLayer_LSFGVK_frame_generation.json";
    };

    # 首次生成默认配置，之后由 lsfg-vk-ui 接管调参，Nix 不覆盖。
    home.activation.lsfgVkConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      conf="$HOME/.config/lsfg-vk/conf.toml"
      if [ ! -f "$conf" ]; then
        mkdir -p "$(dirname "$conf")"
        cat > "$conf" <<'EOF'
version = 2

[global]
log_level = "info"

[[profile]]
name = "DRG"
active_in = ["548430", "FSD-Win64-Shipping.exe"]
multiplier = 2
flow_scale = 0.85
performance_mode = true
pacing = "vsync"
EOF
      fi
    '';
  };
}
