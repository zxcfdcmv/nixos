# OpenCode 提供商配置。
#
# 所有上游统一走本机 CLIProxyAPI；客户端密钥在启动时从 CLIProxyAPI 状态目录读取。
{ config, pkgs, lib, ... }:

let
  # 模型 / 动态路由的单一事实来源，和 common.nix、jcode.nix 共用。
  aiLib = import ../lib.nix { inherit lib; };
  cf = import ../models/cf.nix { inherit lib; };
  nimModels = import ../models/nim.nix;
  sub2apiModels = import ../models/sub2api.nix;
  zenModels = import ../models/zen.nix;
  oauthModels = import ../models/oauth.nix;
  prefixes = import ../models/prefixes.nix;

  # 模型 ID 带供应商前缀，避免不同上游同名模型在 provider 下互相覆盖。
  inherit (aiLib) labelModels;

  # OpenCode 以 limit.context 声明上下文窗口，输出上限统一用 32768 兜底。
  mkModel = { name, context, vision ? false, ... }:
    {
      inherit name;
      limit = {
        inherit context;
        output = 32768;
      };
      capabilities = {
        tools = true;
        input = if vision then [ "text" "image" ] else [ "text" ];
        output = [ "text" ];
      };
    };

  cfModels = cf.models;

  cfModelSet = builtins.listToAttrs (map (model: {
    name = model.id;
    value = (mkModel model) // { modelID = model.id; };
  }) (labelModels prefixes.cf cfModels));

  nimModelSet = builtins.listToAttrs (map (model: {
    name = model.id;
    value = (mkModel {
      inherit (model) name context;
      vision = builtins.elem "image" model.input;
    }) // { modelID = model.id; };
  }) (labelModels prefixes.nim nimModels));

  openrouterId = "${prefixes.openrouter}/free";
  openrouterModelSet = {
    ${openrouterId} = (mkModel {
      name = "${prefixes.openrouter} · OpenRouter Free Router";
      context = 131072;
    }) // { modelID = openrouterId; };
  };

  mkZenModel = model: {
    inherit (model) name;
    limit = {
      inherit (model) context output;
    };
    capabilities = {
      tools = true;
      inherit (model) input;
      output = [ "text" ];
    } // lib.optionalAttrs (model.reasoning or false) {
      reasoning = {
        supported = true;
        effort = model.thinkingLevels;
      };
    };
  };

  mkZenModelSet = prefix: builtins.listToAttrs (map (model: {
    name = model.id;
    value = mkZenModel model;
  }) (labelModels prefix zenModels));

  zenModelSet = mkZenModelSet prefixes.zen;
  fnosModelSet = mkZenModelSet prefixes.fnos;

  oauthModelSet = builtins.listToAttrs (map (model: {
    name = model.id;
    value = mkZenModel model;
  }) (labelModels prefixes.oauth oauthModels));

  # OpenCode 2 的模型声明格式：能力/推理写在 capabilities 里，
  # reasoning.effort 会自动生成对应的 #variant（low/high/max 等）。
  # 旧版的 reasoning/modalities/对象形式 variants 在 v2 里是非法字段，
  # 会导致整个 provider 被判定为 malformed 而跳过。
  mkSub2apiModel = { name, context, output, input ? [ "text" ], effort ? null, ... }:
    {
      inherit name;
      limit = { inherit context output; };
      capabilities = {
        tools = true;
        inherit input;
        output = [ "text" ];
        reasoning = { supported = true; } // lib.optionalAttrs (effort != null) {
          inherit effort;
        };
      };
    };

  sub2apiModelSet = builtins.listToAttrs (map (model: {
    name = model.id;
    value = mkSub2apiModel model;
  }) (labelModels prefixes.sub2api sub2apiModels));

  cliproxyModelSet =
    cfModelSet
    // nimModelSet
    // openrouterModelSet
    // sub2apiModelSet
    // zenModelSet
    // fnosModelSet
    // oauthModelSet;

  # OpenCode 2 的模型请求由后台 service 执行，CLI 里 export 的变量到不了
  # service。这里在密钥或 home-manager 配置层变化时同步进 service 并重启。
  opencodeEnv = pkgs.writeShellScript "opencode-env" ''
    # 图形会话启动时不一定继承 hm-session-vars.sh；显式指向
    # home-manager 生成的声明式配置层，保证模型列表总能被加载。
    export OPENCODE_CONFIG="${config.xdg.configHome}/opencode/home-manager.json"

    clientKey="$(cat "''${XDG_STATE_HOME:-$HOME/.local/state}/cliproxyapi/secrets/client-key" 2>/dev/null || true)"
    if [ -n "$clientKey" ]; then
      export CLIPROXYAPI_API_KEY="$clientKey"
    fi

    restart=0
    syncServiceEnv() {
      name="$1"
      value="$2"
      [ -n "$value" ] || return 0
      current="$(${lib.getExe pkgs.opencode} service get env "$name" 2>/dev/null || true)"
      if [ "$current" != "$value" ]; then
        ${lib.getExe pkgs.opencode} service set env "$name" "$value" >/dev/null 2>&1 || true
        restart=1
      fi
    }

    syncServiceEnv CLIPROXYAPI_API_KEY "''${CLIPROXYAPI_API_KEY:-}"
    syncServiceEnv OPENCODE_CONFIG "''${OPENCODE_CONFIG:-}"

    # 和 OPENCODE_CONFIG 同理：CLI 层直接读 home-manager 生成的文件，不依赖
    # hm-session-vars.sh 是否生效（从图形会话、快捷方式、旧 shell 里启动时经常没有，
    # 结果就是插件列表一直停在服务里那份旧值）。
    cliLayer="${config.xdg.configHome}/opencode/home-manager-cli.json"
    if [ -z "''${OPENCODE_CLI_CONFIG_CONTENT:-}" ] && [ -r "$cliLayer" ]; then
      OPENCODE_CLI_CONFIG_CONTENT="$(cat "$cliLayer")"
      export OPENCODE_CLI_CONFIG_CONTENT
    fi
    syncServiceEnv OPENCODE_CLI_CONFIG_CONTENT "''${OPENCODE_CLI_CONFIG_CONTENT:-}"

    if [ "$restart" = 1 ]; then
      ${lib.getExe pkgs.opencode} service restart >/dev/null 2>&1 || true
    fi

    :
  '';

  idleStopScript = pkgs.writeShellScript "opencode-idle-stop" ''
    set -u
    export PATH="${lib.makeBinPath [ pkgs.coreutils ]}:$PATH"

    stateDir="${config.xdg.stateHome}/opencode"
    stamp="$stateDir/idle-stop.stamp"
    mkdir -p "$stateDir"

    server=0
    client=0
    for proc in /proc/[0-9]*; do
      [ -r "$proc/cmdline" ] || continue
      argv0=""
      cmd=""
      while IFS= read -r -d $'\0' arg; do
        if [ -z "$argv0" ]; then
          argv0="$arg"
        fi
        cmd="$cmd $arg"
      done < "$proc/cmdline" 2>/dev/null || true
      case "$cmd" in
        *"/.opencode-wrapped serve --service"*|*"/opencode serve --service"*) server=1 ;;
      esac
      case "$argv0" in
        opencode|*/opencode|ocd|*/ocd)
          case "$cmd" in
            *" serve --service"*) ;;
            *) client=1 ;;
          esac
          ;;
      esac
    done

    if [ "$client" = 1 ]; then
      touch "$stamp"
      exit 0
    fi

    if [ "$server" = 0 ]; then
      rm -f "$stamp"
      exit 0
    fi

    if [ ! -e "$stamp" ]; then
      touch "$stamp"
      exit 0
    fi

    now="$(date +%s)"
    updated="$(stat -c %Y "$stamp")"
    if [ "$((now - updated))" -lt 1800 ]; then
      exit 0
    fi

    ${lib.getExe pkgs.opencode} service stop >/dev/null 2>&1 || true
    rm -f "$stamp"
    echo "stopped idle opencode service"
  '';

  # 清掉超过保留期、只问了几次且未归档的旧会话，并在服务停止时压缩数据库。
  opencodeSessionPrune = pkgs.writeShellScriptBin "opencode-session-prune" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils pkgs.sqlite ]}:$PATH"

    RETENTION_DAYS="''${RETENTION_DAYS:-30}"
    MAX_MESSAGES="''${MAX_MESSAGES:-8}"
    MAX_USER_MESSAGES="''${MAX_USER_MESSAGES:-2}"
    DRY_RUN="''${DRY_RUN:-0}"
    for v in "$RETENTION_DAYS" "$MAX_MESSAGES" "$MAX_USER_MESSAGES"; do
      [[ "$v" =~ ^[0-9]+$ ]] || { echo "invalid numeric setting: $v" >&2; exit 2; }
    done

    stateDir="''${XDG_DATA_HOME:-$HOME/.local/share}/opencode"
    db="$stateDir/opencode.db"
    [ -f "$db" ] || exit 0

    client=0
    server=0
    for proc in /proc/[0-9]*; do
      [ -r "$proc/cmdline" ] || continue
      argv0=""
      cmd=""
      while IFS= read -r -d $'\0' arg; do
        if [ -z "$argv0" ]; then argv0="$arg"; fi
        cmd="$cmd $arg"
      done < "$proc/cmdline" 2>/dev/null || true
      case "$cmd" in
        *" serve --service"*)
          case "$argv0" in
            opencode|*/opencode|*/.opencode-wrapped|ocd|*/ocd) server=1 ;;
          esac
          ;;
      esac
      case "$argv0" in
        opencode|*/opencode|ocd|*/ocd)
          case "$cmd" in
            *" serve --service"*) ;;
            *) client=1 ;;
          esac
          ;;
      esac
    done

    if [ "$DRY_RUN" != 1 ]; then
      if [ "$client" = 1 ]; then
        echo "opencode client running; skip session prune"
        exit 0
      fi
      if [ "$server" = 1 ]; then
        ${lib.getExe opencodeWrapped} service stop >/dev/null 2>&1 || true
      fi
    fi

    cte="WITH m AS (SELECT session_id, COUNT(*) AS n, SUM(CASE WHEN type = 'user' THEN 1 ELSE 0 END) AS u FROM session_message GROUP BY session_id)"
    cond="s.parent_id IS NULL
      AND s.time_updated < (strftime('%s','now') - $RETENTION_DAYS * 86400) * 1000
      AND COALESCE(m.n, 0) <= $MAX_MESSAGES
      AND COALESCE(m.u, 0) <= $MAX_USER_MESSAGES
      AND s.time_archived IS NULL
      AND NOT EXISTS (SELECT 1 FROM session_v2 c WHERE c.parent_id = s.id)"

    if [ "$DRY_RUN" = 1 ]; then
      sqlite3 -readonly "$db" "$cte SELECT COUNT(*) FROM session_v2 s LEFT JOIN m ON m.session_id = s.id WHERE $cond;"
      sqlite3 -readonly "$db" "$cte SELECT s.id || ' | messages=' || COALESCE(m.n, 0) || ' user=' || COALESCE(m.u, 0) || ' | ' || COALESCE(s.title, ''') FROM session_v2 s LEFT JOIN m ON m.session_id = s.id WHERE $cond ORDER BY s.time_updated;"
      exit 0
    fi

    removed=$(sqlite3 "$db" "$cte SELECT COUNT(*) FROM session_v2 s LEFT JOIN m ON m.session_id = s.id WHERE $cond;")
    if [ "$removed" -gt 0 ]; then
      sqlite3 "$db" "PRAGMA foreign_keys = ON; BEGIN IMMEDIATE; $cte DELETE FROM session_v2 WHERE id IN (SELECT s.id FROM session_v2 s LEFT JOIN m ON m.session_id = s.id WHERE $cond); COMMIT;"
      sqlite3 "$db" "VACUUM;"
      echo "opencode-session-prune: removed $removed sessions"
    fi
  '';

  # 保留原包的版本和 passthru，避免 programs.opencode 把它当成 OpenCode 1。
  opencodeWrapped = pkgs.symlinkJoin {
    name = "opencode-${pkgs.opencode.version}-wrapped";
    paths = [ pkgs.opencode ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/opencode --run 'source ${opencodeEnv}'
    '';
    passthru = pkgs.opencode.passthru or { };
    meta = pkgs.opencode.meta;
  };
in
{

  home.packages = with pkgs; [ snip opencodeSessionPrune ];

  # OpenCode 全局指令，由 ~/.config/opencode/AGENTS.md 自动加载。
  xdg.configFile."opencode/AGENTS.md".source = ../AGENTS.md;

  # opencode 本体由 programs.opencode 安装，common.nix 里不要再重复列一遍。
  programs.opencode = {
    enable = true;
    package = opencodeWrapped;
    enableMcpIntegration = false;
    mutableSettings = true;

    cli = {
      theme = {
        name = "system";
        mode = "system";
      };
      session = {
        # 2.3.0 起原生默认就是 low（整段工具调用收成一行）；
        # 显式写出来，避免以后升级改动默认值。
        verbosity = "low";
        sidebar = "hide";
      };
      plugins = [
        {
          package = "@cardinal4/opencode-fold-diffs";
          options = {
            min_lines = 0;
            lines = 0;
            bash = true;
            bash_lines = 1;
            bash_output = true;
            stats = false;
          };
        }
      ];
    };

    settings = {
      plugin = [
        "@tarquinen/opencode-dcp"
        "opencode-snip"
      ];
      providers = {
        cliproxyapi = {
          name = "CLIProxyAPI";
          env = [ "CLIPROXYAPI_API_KEY" ];
          package = "@opencode/ai/providers/openai-compatible";
          compatibility = {
            maxTokensField = "max_tokens";
          };
          settings = {
            baseURL = "http://127.0.0.1:8317/v1";
            apiKey = "{env:CLIPROXYAPI_API_KEY}";
          };
          models = cliproxyModelSet;
        };
      };
    };
  };

  systemd.user.services."opencode-idle-stop" = {
    Unit.Description = "Stop idle OpenCode shared server";
    Service = {
      Type = "oneshot";
      ExecStart = idleStopScript;
    };
  };

  systemd.user.timers."opencode-idle-stop" = {
    Unit.Description = "Check for idle OpenCode shared server";
    Timer = {
      OnBootSec = "5min";
      OnUnitActiveSec = "10min";
      Persistent = true;
      Unit = "opencode-idle-stop.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services."opencode-session-prune" = {
    Unit.Description = "Prune old low-value OpenCode sessions";
    Service = {
      Type = "oneshot";
      ExecStart = "${opencodeSessionPrune}/bin/opencode-session-prune";
    };
  };

  systemd.user.timers."opencode-session-prune" = {
    Unit.Description = "Daily prune old low-value OpenCode sessions";
    Timer = {
      OnCalendar = "*-*-* 04:00:00";
      Persistent = true;
      Unit = "opencode-session-prune.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
