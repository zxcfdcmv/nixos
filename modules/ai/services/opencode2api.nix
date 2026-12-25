# OpenCode Zen 本地网关。CLIProxyAPI 等客户端只连 127.0.0.1:8080，不直接处理
# OpenCode 免费层的客户端签名/TLS 指纹。密钥在服务启动时从 rbw 读入
# runtime 目录，不进入 Nix store。
{ pkgs, lib, userSettings, ... }:

let
  # 上游是静态 Go 二进制；源码构建要下载一堆 Go modules，当前网络下不稳定，
  # 直接取 release 资产。升级时改 version，让 nix 报出新的 hash 填回。
  opencode2api = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "opencode2api";
    version = "1.5.2";

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/jasonxu114514/opencode2api/releases/download/v${version}/opencode2api_v${version}_linux_amd64.tar.gz";
      hash = "sha256-89e9bMGmIIFLHEZv94+07Rc8tLnN2sUhbhz7xblsF0Q=";
    };

    sourceRoot = "opencode2api_v${version}_linux_amd64";

    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    installPhase = ''
      runHook preInstall
      install -Dm755 opencode2api $out/bin/opencode2api
      install -Dm644 LICENSE $out/share/doc/opencode2api/LICENSE
      runHook postInstall
    '';

    meta = {
      description = "OpenCode Zen local gateway";
      homepage = "https://github.com/jasonxu114514/opencode2api";
      license = lib.licenses.gpl3Only;
      mainProgram = "opencode2api";
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  # 免费层按 key 限流，匿名池在部分出口会直接 429；这里用现有 Zen key。
  # 多个 key 就往列表里加 rbw 条目名，脚本会生成 zen_keys 数组。
  zenKeyNames = [ "oc_foxmail" "oc_outlook"  "oc_google" "oc_163" "oc_cfapi1" "oc_cfapi2" "oc_cfapi3" "oc_cfapi4" "oc_cfapi5" "oc_cfapi6"];

  # 配置里有密钥，只能运行时生成；systemd 的 RuntimeDirectory 随服务销毁。
  # 本机到 opencode.ai 的 IPv6 路由不可达，双栈解析拿到 AAAA 时连接直接
  # transport 失败并让整次请求返回 502；direct4 把上游连接限定到 IPv4。
  #
  # warp 让手动 Zen key 的免费流量走 Cloudflare 自己的隧道，绕开本机出口的
  # 上游限流和那条不稳的 DNS 路径；Go/付费/OAuth 流量仍走 proxies。
  # pool_size 是并发出口数，被 block 时才替换出口，不是定时换 IP。
  # proxy_fallback 保持 false：否则被 block 时退回 direct4，等于暴露本机公网 IP。
  #
  # failure_cooldown_seconds 默认 15 秒，对这里 30 秒内成簇的故障偏长，收到 5。
  gatewayConfig = pkgs.writeShellScript "opencode2api-config" ''
    set -eu
    out="$1"
    warp=false
    [ -e /sys/class/net/CloudflareWARP ] && warp=true
    keys="$(
      for name in ${lib.escapeShellArgs zenKeyNames}; do
        ${lib.getExe pkgs.rbw} get "$name"
      done | ${lib.getExe pkgs.jq} -R . | ${lib.getExe pkgs.jq} -s .
    )"
    ${lib.getExe pkgs.jq} -n --argjson keys "$keys" --argjson warp "$warp" '{
      listen: "127.0.0.1:8080",
      server_keys: ["local-key"],
      zen_keys: $keys,
      go_keys: [],
      anonymous: false,
      prefer: "zen",
      proxies: ["direct4"],
      warp: {
        enabled: ($warp | not),
        pool_size: 8,
        stack: "ipv4",
        proxy_fallback: false
      },
      models: { free_only: true },
      performance: { failure_cooldown_seconds: 5 },
      webui: { enabled: false },
      logging: { level: "info" }
    }' > "$out"
    chmod 600 "$out"
  '';
in
{
  home.packages = [ opencode2api ];

  # 用户级服务即可：只有本用户访问，密钥也只在用户会话里的 rbw 可读。
  systemd.user.services.opencode2api = {
    Unit = {
      Description = "OpenCode Zen gateway";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };

    Service = {
      Type = "simple";
      ExecStartPre = "${gatewayConfig} %t/opencode2api/config.json";
      ExecStart = "${opencode2api}/bin/opencode2api -config %t/opencode2api/config.json";
      RuntimeDirectory = "opencode2api";
      Restart = "on-failure";
      RestartSec = 10;
    };

    Install.WantedBy = [ "default.target" ];
  };
}
