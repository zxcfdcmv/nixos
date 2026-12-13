# modules/nixos/easytier.nix
{ ... }:

let
  # 控制台按 machine-id 认设备，不固定的话每个进程（尤其是 systemd 从
  # /var/lib/easytier 启动时）都会生成新 ID，控制台上就表现为"等待设备上线"。
  machineId = "29643e5e-cfeb-8eef-f82e-dd7b69235016";
  # 实际 tun 名由控制台下发的配置决定，--dev-name 会被它覆盖。
  tunName = "tun0";
in
{
  services.easytier = {
    enable = true;
    instances.default = {
      # 官方共享节点（public.easytier.cn）已停止服务，只能走控制台接入。
      configServer = "tcp://et-web.console.easytier.net:22020/etk_d878055113c495d627dfb9019319695b2ef36c2289903325";
      # extraArgs 每个元素就是一个 argv，带空格会被 easytier-core 当成未知参数。
      extraArgs = [ "--secure-mode=true" "--machine-id" machineId ];
    };
  };

  # 把虚拟网卡整体加进 trustedInterfaces，联机游戏就不用逐个放行端口。
  networking.firewall.trustedInterfaces = [ tunName ];

  # 默认 listener 监听 tcp/udp 11010，放行后才能被其他节点连上。
  networking.firewall = {
    allowedTCPPorts = [ 11010 ];
    allowedUDPPorts = [ 11010 ];
  };
}
