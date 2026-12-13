{ config, lib, pkgs, nix-cachyos-kernel, ... }:
{
  nixpkgs.overlays = [ nix-cachyos-kernel.overlays.pinned ];

  # TODO: 7.3.4 内核在 BH workqueue (bh_worker) 有回归，开机 ~1.5s 直接 panic。
  # 等 7.3.5+ 修复后改回 pkgs.linuxPackages_zen。
  boot.kernelPackages = pkgs.linuxPackages_6_18;
  # boot.kernelPackages = pkgs.linuxPackages_zen;
  # boot.kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-bore;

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
    algorithm = "lz4";      # 速度快、CPU 占用低
    memoryPercent = 50;     # 最多用 50% RAM 做压缩 swap
    priority = 100;         # 优先使用 zram，其次才是磁盘 swap
  };

  # 原生保持 performance 并开机开 turbo（acpi-cpufreq 下 boost 开关控制睿频）。
  # 关掉 auto-cpufreq 后无人再把它写回 0。
  powerManagement.cpuFreqGovernor = "performance";
  systemd.tmpfiles.rules = [
    "w /sys/devices/system/cpu/cpufreq/boost - - - - 1"
  ];

  # 降低 SMT 跨核 split-lock 的检测罚；gamemode 试图用 pkexec 改它但无权限，这里直接设 0。
  boot.kernel.sysctl."kernel.split_lock_mitigate" = 0;
}
