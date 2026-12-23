# modules/nixos/dae.nix
{ config, lib, pkgs, userSettings, ... }:
let
  liveConfig = "${userSettings.dotfilesDir}/assets/config/dae/config.dae";

  warpCli = "${pkgs.cloudflare-warp}/bin/warp-cli --accept-tos";

  oc2apiRestart = pkgs.writeShellScript "opencode2api-restart" ''
    uid="$(${lib.getExe' pkgs.coreutils "id"} -u ${userSettings.username} 2>/dev/null || true)"
    [ -n "$uid" ] || exit 0
    ${lib.getExe' pkgs.util-linux "runuser"} -u ${userSettings.username} -- \
      env XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
      ${lib.getExe' pkgs.systemd "systemctl"} --user restart --no-block opencode2api || true
  '';

  warpSetup = pkgs.writeShellScript "warp-proxy-setup" ''
    # 等 daemon 就绪（最多 30 秒）
    for i in $(seq 1 30); do
      ${warpCli} registration show >/dev/null 2>&1 && break
      sleep 1
    done

    if ${warpCli} registration show 2>&1 | grep -qi "not registered"; then
      ${warpCli} registration new || true
    fi

    # 清掉历史遗留的 endpoint override；之前它被钉死在一个 IPv6 地址，而本机
    # 没有 IPv6 默认路由，导致整条隧道 NetworkUnreachable。
    ${warpCli} tunnel endpoint reset || true

    ${warpCli} mode warp+doh || true
    ${warpCli} connect          || true

    # 隧道建立后再让 opencode2api 关掉内置 WARP，否则它会和系统 WARP 抢路由。
    for i in $(seq 1 30); do
      ${warpCli} status 2>/dev/null | grep -q '^Status update: Connected' && break
      sleep 1
    done
    if ${warpCli} status 2>/dev/null | grep -q '^Status update: Connected'; then
      ${oc2apiRestart}
    fi
  '';

  warpTeardown = pkgs.writeShellScript "warp-proxy-teardown" ''
    for i in $(seq 1 30); do
      [ ! -e /sys/class/net/CloudflareWARP ] && break
      sleep 1
    done
    ${oc2apiRestart}
  '';
in
{
  services = {
    dae = {
      enable = true;
      configFile = pkgs.writeText "dae-dummy" "global { lan_interface: auto; wan_interface: auto; }";
      assets = with pkgs; [ v2ray-geoip v2ray-domain-list-community ];
    };

    cloudflare-warp = {
      enable = true;
    };
  };

  systemd.services = {
    dae = {
      wantedBy = lib.mkForce [ ];
      requiredBy = lib.mkForce [ ];
      conflicts = [ "cloudflare-warp.service" ];
      after = [ "cloudflare-warp.service" ];
      serviceConfig = {
        LoadCredential = lib.mkForce [ ];
        ExecStartPre = lib.mkForce [ "" "${pkgs.dae}/bin/dae validate -c ${liveConfig}" ];
        ExecStart = lib.mkForce [ "" "${pkgs.dae}/bin/dae run --disable-timestamp -c ${liveConfig}" ];
      };
    };

    cloudflare-warp = {
      wantedBy = lib.mkForce [ ];
      requiredBy = lib.mkForce [ ];
      conflicts = [ "dae.service" ];
      after = [ "dae.service" ];
      serviceConfig = {
        ExecStartPost = [ "${warpSetup}" ];
        ExecStopPost = [ "${warpTeardown}" ];
        # ExecStopPost 用 runuser 重启用户级 opencode2api，需要能切换 uid/gid。
        CapabilityBoundingSet = lib.mkForce [
          "CAP_NET_ADMIN"
          "CAP_NET_BIND_SERVICE"
          "CAP_SYS_PTRACE"
          "CAP_SETUID"
          "CAP_SETGID"
        ];
      };
    };
  };
}
