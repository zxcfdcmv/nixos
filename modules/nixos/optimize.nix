{ config, lib, pkgs, nix-cachyos-kernel, ... }:
{
  nixpkgs.overlays = [ nix-cachyos-kernel.overlays.pinned ];

  # 回退 6.18：7.3.8 CachyOS 内核的 modules/nvidia 模块无缓存，会触发本机编译。
  boot.kernelPackages = pkgs.linuxPackages_6_18;
  # boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-bore;
  boot.kernelParams = [
    "preempt=full"
    "mitigations=off"
    "nowatchdog"
    "nmi_watchdog=0"
    "transparent_hugepage=always"
  ];
  boot.kernelModules = [ "ntsync" ];

  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id.indexOf("com.feralinteractive.GameMode.") === 0 &&
          subject.isInGroup("gamemode")) {
        return polkit.Result.YES;
      }
    });
  '';

  services.udev.extraRules = ''
    KERNEL=="ntsync", GROUP="video", MODE="0660"
  '';

  services = {
    # ananicy = {
    #   enable = true;
    #   package = pkgs.ananicy-cpp;
    #   rulesProvider = pkgs.ananicy-rules-cachyos;
    # };

    system76-scheduler = {
      enable = true;
      settings = {
        processScheduler = {
          # 前台窗口自动提升优先级
          foregroundBoost.enable = true;
          # PipeWire 音频线程优化
          pipewireBoost.enable = true;
        };
      };
    };
    # auto-cpufreq 会误判电池状态（满电"Not charging"被当电池模式），按
    # battery.turbo=never 把 cpufreq/boost 压成 0，4800H 锁死 2.9GHz 基频；
    # gamemode/schedulers 已能提频，这里禁用，改用下方原生 performance + boost。
    # auto-cpufreq.enable = true;
    # scx-loader 关掉，用内核默认 EEVDF。
    # 原配置的 `package = pkgs.scx.full` 不含 scx_loader 守护进程，unit 一直缺
    # ExecStart、从未启动（实际一直跑 EEVDF）。修好后 lavd --autopilot 是能效策略，
    # 在 UE4 单主线程游戏里造成帧时抖动（实测掉到几帧）；EEVDF 反而更稳。
    # scx-loader = {
    #   enable = true;
    #   config = { default_sched = "scx_lavd"; };
    # };

    earlyoom = {
      enable = true;
      freeMemThreshold = 8;
      freeSwapThreshold = 5;
      extraArgs = [
        "-g"
        "--avoid" "^(vxwm|river|kwm|driftwm|pipewire|Xwayland|systemd)$"
        "--prefer" "^(electron|chrome|firefox|edge|nix-build|cc1plus|nh|rustc)$"
      ];
    };
  };

  zramSwap = {
    enable = true;
    algorithm = "zstd";     # 比 lz4 压缩率高，16 线程下开销可接受
    memoryPercent = 50;
    priority = 100;
  };

  # 桌面用 schedutil 省电降温，gamemode 启动游戏时自动切 performance 再恢复，
  # 避免长时间锁 performance 触发过热降频反而掉帧。
  powerManagement.cpuFreqGovernor = "schedutil";
  systemd.tmpfiles.rules = [
    "w /sys/devices/system/cpu/cpufreq/boost - - - - 1"
  ];

  boot.kernel.sysctl = {
    "kernel.split_lock_mitigate" = 0;
    "vm.swappiness" = 150;
    "vm.page-cluster" = 0;
  };
}
