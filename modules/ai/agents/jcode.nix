# jcode（1jehuang/jcode）声明式安装与 provider 配置。
# 上游 flake.nix 只有 devShells、nixpkgs 无 jcode、grigio 停在 v0.93.0，
# 所以直接用官方 release 预编译二进制。
#
# 实测约定：config.toml 在 ~/.jcode/；key 走 api_key_env + env_file（相对
# ~/.config/jcode/），不支持 `!命令` 取 key，所以用 wrapper 每次启动时从
# CLIProxyAPI 状态目录刷新客户端密钥。
{ pkgs, lib, userSettings, ... }:

let
  version = "1.12.0";

  # jcode 不支持 `!command` 取 key，只能用 env_file。每次启动时读取
  # CLIProxyAPI 的 client-key；取不到就保留旧文件，不写空值。
  jcodeEnvRefresh = pkgs.writeShellScript "jcode-refresh-env" ''
    set -u
    env_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/jcode"
    env_file="$env_dir/providers.env"
    state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/cliproxyapi"
    client_key="$(cat "$state_dir/secrets/client-key" 2>/dev/null || true)"
    [ -n "$client_key" ] || exit 0
    mkdir -p "$env_dir"
    tmp=$(mktemp)
    printf 'JCODE_CLIPROXYAPI_KEY=%s\n' "$client_key" > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$env_file"
  '';

  # 顶层子命令名，用来判断一次 jcode 调用是不是 TUI（无子命令）。
  jcodeSubcommands = "mcp|serve|acp|server|connect|run|login|account|mobile|repl|update|version|usage|telemetry|self-dev|debug|auth|provider|memory|session|ambient|cloud|pair|permissions|transcript|companion|dictate|setup-hotkey|setup-launcher|browser|replay|model|provider-test-coverage|provider-doctor|auth-test|restart|menubar|api-bridge|help|exec-worker|serverless-gateway";

  # 最后一个 TUI 退出后停掉后台 daemon/companion；还有别的 TUI 就什么都不做。
  jcodeTuiCleanup = pkgs.writeShellScript "jcode-tui-cleanup" ''
    set -u
    unwrapped="$1"
    sub_re='^(${jcodeSubcommands})$'
    tui=0
    pids=()
    inhibit=()

    for d in /proc/[0-9]*; do
      [ -O "$d" ] || continue
      mapfile -d "" -t args < "$d/cmdline" 2>/dev/null || continue
      [ ''${#args[@]} -gt 0 ] || continue
      base=''${args[0]##*/}
      if [ "$base" = systemd-inhibit ]; then
        for a in "''${args[@]:1}"; do
          if [ "$a" = --who=jcode ]; then inhibit+=("''${d#/proc/}"); break; fi
        done
        continue
      fi
      [ "$base" = .jcode-unwrapped ] || continue
      is_tui=1
      for a in "''${args[@]:1}"; do
        if [[ "$a" =~ $sub_re ]]; then is_tui=0; break; fi
      done
      if [ "$is_tui" = 1 ]; then tui=$((tui + 1)); fi
      pids+=("''${d#/proc/}")
    done

    [ "$tui" -eq 0 ] || exit 0

    timeout 5 "$unwrapped" server stop --force >/dev/null 2>&1 || true
    for pid in "''${pids[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
    for pid in "''${inhibit[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done

    for _ in 1 2 3 4 5 6 7 8 9 10; do
      alive=0
      for pid in "''${pids[@]}" "''${inhibit[@]}"; do
        [ -d "/proc/$pid" ] && { alive=1; break; }
      done
      [ "$alive" = 0 ] && break
      sleep 0.1
    done
    for pid in "''${pids[@]}" "''${inhibit[@]}"; do kill -KILL "$pid" 2>/dev/null || true; done
    exit 0
  '';

  # TUI 结束时终端可能先发 SIGHUP：wrapper 忽略它，子进程用默认处置，
  # 这样窗口被关掉也会走到退出清理。
  jcodeWrapper = pkgs.writeShellScript "jcode" ''
    set -u
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}:''${PATH:-}
    ${jcodeEnvRefresh}
    self="$(readlink -f "$0")"
    unwrapped="''${self%/*}/.jcode-unwrapped"

    sub_re='^(${jcodeSubcommands})$'
    tui=1
    for arg in "$@"; do
      case "$arg" in
        -h|--help|-V|--version) tui=0 ;;
      esac
      [[ "$arg" =~ $sub_re ]] && tui=0
    done
    [ -t 0 ] && [ -t 1 ] || tui=0

    status=0
    if [ "$tui" = 1 ]; then
      trap "" HUP
      ${pkgs.coreutils}/bin/env --default-signal=HUP "$unwrapped" "$@" || status=$?
      ${jcodeTuiCleanup} "$unwrapped" || true
    else
      "$unwrapped" "$@" || status=$?
    fi
    exit "$status"
  '';

  # jcode 没有公开的 session delete 子命令，直接清理旧的未收藏低价值会话文件及附属状态。
  jcodeSessionPrune = pkgs.writeShellScriptBin "jcode-session-prune" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils pkgs.jq pkgs.sqlite ]}:$PATH"

    RETENTION_DAYS="''${RETENTION_DAYS:-30}"
    MAX_MESSAGES="''${MAX_MESSAGES:-8}"
    MAX_USER_MESSAGES="''${MAX_USER_MESSAGES:-2}"
    DRY_RUN="''${DRY_RUN:-0}"
    for v in "$RETENTION_DAYS" "$MAX_MESSAGES" "$MAX_USER_MESSAGES"; do
      [[ "$v" =~ ^[0-9]+$ ]] || { echo "invalid numeric setting: $v" >&2; exit 2; }
    done

    dir="''${JCODE_HOME:-$HOME/.jcode}"
    sessions="$dir/sessions"
    [ -d "$sessions" ] || exit 0

    if [ "$DRY_RUN" != 1 ]; then
      for proc in /proc/[0-9]*; do
        [ -O "$proc" ] || continue
        mapfile -d "" -t args < "$proc/cmdline" 2>/dev/null || continue
        [ "''${#args[@]}" -gt 0 ] || continue
        base="''${args[0]##*/}"
        if [ "$base" = ".jcode-unwrapped" ]; then
          echo "jcode running; skip session prune"
          exit 0
        fi
      done
    fi

    now=$(date +%s)
    cutoff=$((now - RETENTION_DAYS * 86400))
    count=0
    for f in "$sessions"/session_*.json; do
      [ -f "$f" ] || continue
      mtime=$(stat -c %Y "$f")
      [ "$mtime" -lt "$cutoff" ] || continue
      id=$(basename "$f" .json)
      case "$id" in session_*) ;; *) continue ;; esac
      saved=$(jq -r '.saved // false' "$f" 2>/dev/null) || continue
      [ "$saved" = "true" ] && continue
      n=$(jq -r '.messages | length' "$f" 2>/dev/null) || continue
      u=$(jq -r '[.messages[]? | select(.role == "user" and (.display_role // "") == "")] | length' "$f" 2>/dev/null) || continue
      if [ "$n" -gt "$MAX_MESSAGES" ] || [ "$u" -gt "$MAX_USER_MESSAGES" ]; then
        continue
      fi
      count=$((count + 1))
      if [ "$DRY_RUN" = 1 ]; then
        echo "would prune $id (messages=$n user=$u)"
        continue
      fi
      rm -f "$sessions/$id".*
      rm -f "$dir/todos/$id"* "$dir/edit-stats/$id"* "$dir/remote-loops/$id"* 2>/dev/null || true
      if [ -f "$dir/session-metadata-v1.sqlite3" ]; then
        sqlite3 "$dir/session-metadata-v1.sqlite3" "DELETE FROM recent_sessions WHERE session_id = '$id';" >/dev/null 2>&1 || true
      fi
    done
    echo "jcode-session-prune: pruned $count sessions"
  '';

  jcode = pkgs.stdenv.mkDerivation {
    pname = "jcode";
    inherit version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/1jehuang/jcode/releases/download/v${version}/jcode-linux-x86_64.tar.gz";
      hash = "sha256-7vhJsJcFz0FOuBtuvadFjKpVAMSBE82pE5PG4FP03Dw=";
    };

    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    nativeBuildInputs = [ pkgs.autoPatchelfHook ];

    installPhase = ''
      runHook preInstall
      install -Dm755 jcode-linux-x86_64.bin $out/bin/.jcode-unwrapped
      runHook postInstall
    '';

    postFixup = ''
      install -Dm755 ${jcodeWrapper} $out/bin/jcode
    '';

    meta = {
      description = "High-performance coding agent harness";
      homepage = "https://github.com/1jehuang/jcode";
      license = lib.licenses.mit;
      mainProgram = "jcode";
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  aiLib = import ../lib.nix { inherit lib; };
  cf = import ../models/cf.nix { inherit lib; };
  nimModels = import ../models/nim.nix;
  sub2apiModels = import ../models/sub2api.nix;
  oauthModels = import ../models/oauth.nix;
  prefixes = import ../models/prefixes.nix;

  # 网关 /v1/models 把这个 free 模型的上限报成 200k，active 时动态 catalog
  # 会覆盖静态 context，所以 cliproxyapi 关掉 model_catalog，改用 models/zen.nix。
  zenModels = import ../models/zen.nix;

  # 模型 ID 带供应商前缀，避免不同上游同名模型在 provider 下互相覆盖。
  inherit (aiLib) labelModels;

  # jcode 的 maxTokens/effort 无对应字段，只迁移 id/context_window/input。
  mkModelBlock = provider: m: ''
    [[providers.${provider}.models]]
    id = "${m.id}"
    context_window = ${toString m.context}
    input = [ ${lib.concatMapStringsSep ", " (i: ''"${i}"'') (builtins.filter (i: i == "text" || i == "image") m.input)} ]'';

  cfModels = map (m: {
    inherit (m) id context;
    input = if m.vision then [ "text" "image" ] else [ "text" ];
  }) (labelModels prefixes.cf cf.models);

  nimModelsForClient = map (m: { inherit (m) id context input; }) (labelModels prefixes.nim nimModels);
  sub2apiModelsForClient = map (m: { inherit (m) id context input; }) (labelModels prefixes.sub2api sub2apiModels);

  openrouterModels = [
    { id = "${prefixes.openrouter}/free"; context = 131072; input = [ "text" ]; }
  ];

  zenClientModels = labelModels prefixes.zen zenModels;
  fnosClientModels = labelModels prefixes.fnos zenModels;
  oauthClientModels = labelModels prefixes.oauth oauthModels;

  cliproxyModels = cfModels ++ nimModelsForClient ++ sub2apiModelsForClient ++ openrouterModels ++ zenClientModels ++ fnosClientModels ++ oauthClientModels;

  cliproxyToml = lib.concatMapStringsSep "\n" (mkModelBlock "cliproxyapi") cliproxyModels;

  providerConfig = ''
    [provider]
    default_provider = "cliproxyapi"
    default_model = "${prefixes.zen}/deepseek-v4.1-flash-free"

    # 默认 countdown 会自动跨 provider 重发，遇 free 限额 429（网关拖 50s+）时
    # 还会转到同样用尽的 free 路由，必须手动切。
    cross_provider_failover = "manual"

    # TUI /model 的 provider allowlist（issue #460）；CLI `model list` 不过滤。
    model_picker_providers = [ "cliproxyapi" ]

    [display]
    show_thinking = false

    # 只有 cn.bing.com 稳定可达；默认 DuckDuckGo 会先超时约 15s 再回退 Bing。
    [websearch]
    engine = "bing"
    fallback_engines = []
    bing_market = "zh-CN"

    [providers.cliproxyapi]
    type = "openai-compatible"
    base_url = "http://127.0.0.1:8317/v1"
    auth = "bearer"
    api_key_env = "JCODE_CLIPROXYAPI_KEY"
    env_file = "providers.env"
    requires_api_key = true
    model_catalog = false
    default_model = "${prefixes.zen}/deepseek-v4.1-flash-free"

    ${cliproxyToml}
  '';

  jcodeConfig = pkgs.writeText "jcode-config.toml" providerConfig;
in
{
  home.packages = [ jcode jcodeSessionPrune ];

  # 全局指令，避免多处规则漂移。
  home.file."AGENTS.md".source = ../AGENTS.md;

  # AGENTS.md 是共用文件，不能为 jcode 删条目；偏置写进 jcode 独有文件。
  home.file.".jcode/preferred-tools.md".text = ''
    # jcode 工具偏置
    - 搜代码用自带 agentgrep（内嵌 ripgrep，grep/find/outline/trace 四种模式），
      不要依赖外部 rg/fd/ast-grep；它们不在 NixOS 的 jcode 运行路径里。
    - 网页检索用自带 websearch（已配 Bing），取正文用 webfetch。
    - 深度检索、需登录态/业务头的墙内站点，可用 bash 调外部 wsearch --deep、
      wfetch、agent-browser；这些是兜底，不是首选。
  '';

  # config.toml 可被 jcode 改写（/model 等会 save），不能链回只读 store；
  # 每次重生成 provider 段落，保留用户已切换的 default_provider/model。
  home.activation.jcodeConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    config_dir="$HOME/.jcode"
    config="$config_dir/config.toml"
    mkdir -p "$config_dir"

    cur_provider="$(${lib.getExe pkgs.gnugrep} -m1 '^default_provider' "$config" 2>/dev/null | sed -n 's/^[^=]*= *"\([^"]*\)".*/\1/p' || true)"
    cur_model="$(${lib.getExe pkgs.gnugrep} -m1 '^default_model' "$config" 2>/dev/null | sed -n 's/^[^=]*= *"\([^"]*\)".*/\1/p' || true)"

    cp ${jcodeConfig} "$config"

    # model_catalog=false 只停刷新，context_window 仍优先读已落盘的 /models
    # 缓存（旧值 200K 会盖掉静态 context_window），必须清掉。
    rm -f "$config_dir/cache/zen_local_models.json" "$config_dir/cache/zen_fnos_models.json" "$config_dir/cache/cliproxyapi_models.json"
    case "$cur_provider" in
      zen_local) cur_provider="cliproxyapi"; cur_model="zen/$cur_model" ;;
      zen_fnos) cur_provider="cliproxyapi"; cur_model="fnos/$cur_model" ;;
      sub2api) cur_provider="cliproxyapi"; cur_model="sub2api/$cur_model" ;;
      cf_gateway) cur_provider="cliproxyapi"; cur_model="cf/$cur_model" ;;
      cf_openrouter) cur_provider="cliproxyapi"; cur_model="cf-openrouter/free" ;;
      worker) cur_provider="cliproxyapi"; cur_model="${prefixes.oauth}/''${cur_model#worker/}" ;;
      oauth) cur_provider="cliproxyapi"; cur_model="${prefixes.oauth}/''${cur_model#oauth/}" ;;
      cliproxyapi)
        case "$cur_model" in
          ""|*/*) ;;
          *) cur_model="zen/$cur_model" ;;
        esac
        ;;
    esac
    if [ -n "$cur_provider" ]; then
      sed -i "0,/^default_provider = .*/s|^default_provider = .*|default_provider = \"$cur_provider\"|" "$config"
    fi
    if [ -n "$cur_model" ]; then
      sed -i "0,/^default_model = .*/s|^default_model = .*|default_model = \"$cur_model\"|" "$config"
    fi
    chmod 644 "$config"
  '';

  systemd.user.services."jcode-session-prune" = {
    Unit.Description = "Prune old low-value Jcode sessions";
    Service = {
      Type = "oneshot";
      ExecStart = "${jcodeSessionPrune}/bin/jcode-session-prune";
    };
  };

  systemd.user.timers."jcode-session-prune" = {
    Unit.Description = "Daily prune old low-value Jcode sessions";
    Timer = {
      OnCalendar = "*-*-* 04:30:00";
      Persistent = true;
      Unit = "jcode-session-prune.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # 自定义 [providers.*] 不计入 has_any_available()，不预置就会被当新用户
  # 每次弹 onboarding；预置 onboarding_start_choice_shown=true 跳过。
  home.activation.jcodeOnboarding = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    jcode_dir="$HOME/.jcode"
    hints="$jcode_dir/setup_hints.json"
    mkdir -p "$jcode_dir"
    if [ ! -f "$hints" ]; then
      printf '{"onboarding_start_choice_shown": true}\n' > "$hints"
    elif ! ${lib.getExe pkgs.gnugrep} -q 'onboarding_start_choice_shown" *: *true' "$hints"; then
      ${lib.getExe pkgs.jq} '.onboarding_start_choice_shown = true' "$hints" > "$hints.tmp" && mv "$hints.tmp" "$hints"
    fi
  '';

}

