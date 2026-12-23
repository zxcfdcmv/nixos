# OpenCode 提供商配置。
#
# 所有上游统一走本机 CLIProxyAPI；客户端密钥在启动时从 CLIProxyAPI 状态目录读取。
{ config, pkgs, lib, ... }:

let
  # 模型 / 动态路由的单一事实来源，和 ai.nix、rpi.nix 共用。
  cf = import ./cf-models.nix { inherit lib; };
  sub2apiModels = import ./sub2api-models.nix;
  zenModels = import ./zen-models.nix;
  oauthModels = import ./oauth-models.nix;
  prefixes = import ./cliproxy-prefixes.nix;

  # 模型 ID 带供应商前缀，避免不同上游同名模型在 provider 下互相覆盖。
  labelModels = label: models: map (model: model // {
    id = "${label}/${model.id}";
    name = "${label} · ${model.name}";
  }) models;

  # Zed 的 max_tokens 是上下文窗口，这里对应 OpenCode 的 limit.context。
  # 输出上限 Zed 没有逐模型配置，统一用 32768 兜底。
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
    // openrouterModelSet
    // sub2apiModelSet
    // zenModelSet
    // fnosModelSet
    // oauthModelSet;

  # OpenCode 2 的模型请求由后台 service 执行，CLI 里 export 的变量到不了
  # service。这里在密钥或 home-manager 配置层变化时同步进 service 并重启。
  opencodeEnv = pkgs.writeShellScript "opencode-env" ''
    # Zed 从图形会话启动时不一定继承 hm-session-vars.sh；显式指向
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
    # hm-session-vars.sh 是否生效（从 Zed、快捷方式、旧 shell 里启动时经常没有，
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

  home.packages = with pkgs; [ snip ];

  # OpenCode 全局指令，由 ~/.config/opencode/AGENTS.md 自动加载。
  xdg.configFile."opencode/AGENTS.md".text = ''
    # 工具
    - rg 搜内容、fd 找文件、jq/yq 处理 JSON/YAML、sd 批量替换；
      ast-grep 做结构搜索要写全名（sg 被 setgroups 占了）。
    - 网页：agent-browser read <url> 直接取正文；要点击、登录态、截图用
      open <url> + snapshot（Edge）。直连被墙的站点用 wfetch <url>。
    - 搜索：opencode 用自带网页检索；rpi 没有 websearch/webfetch 工具，用 bash 跑
      wsearch <问题>（加 --deep 走 exa）搜、wfetch <url> 取正文。
      plan 模式只有 read/bash/docs，rpi 联网靠 wsearch / wfetch / agent-browser。
    - 文档：markitdown 读 docx/xlsx/pptx/pdf；pandoc 把 Markdown 转
      docx/pptx（--reference-doc 套模板）；xlsx 用 uvx --with openpyxl
      python -c，docx 段落改动用 python-docx。
    - 库文档：ctx7 library <名字>、ctx7 docs <id> "<主题>"、ctx7 search "<问题>"。

    # 省 token
    - 先 rg -n 拿行号，再 sed -n 'a,bp' 只读那一段，别整份打印。
    - 列目录用 rg --files | head -n 50；多文件先 rg -l；长文档先 rg -n '^#'。
    - 命令输出接 | head -n 30。

    # 系统边界
    - 不跑 nixos-rebuild，改完给我命令；不改 flake.lock，用 nix flake lock。
    - 缺工具用 nix-shell -p <包名> --run '<命令>'，不进交互 shell。
    - 禁 pip/npm/nix-env/nix profile；只有 pip/npm 才有的包，报给我决定。
    - 联网拉依赖 60 秒没明显进展就停，不要反复重试；预计很慢先问我。

    # shell
    - 非交互：不用 vim/less/man，不用交互式 git（git 加 --no-pager -m）。
    - 需要 root 用 sudo -n，失败就停。

    # 文档与注释
    - 默认不写注释。只有行为违反直觉、删掉会让人改错时才写一行，只写原因。
    - 不写：复述代码在做什么、解释参数/配置项含义、记录改动过程或取舍。
    - 文档是手册不是过程记录；只写操作、行为、限制。
    - 只改需求涉及的段落，不顺手重写。
    - 交付前逐句核对：每句话对应代码行为或一条使用约束，对不上的删掉。
  '';

  # opencode 本体由 programs.opencode 安装，ai.nix 里不要再重复列一遍。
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
}
