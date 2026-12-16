# rpi（bigfish1913/pi-rust）声明式安装、模型与插件配置。
#
# 上游只发预编译二进制、没有 flake：gnu 动态包 + fetchurl，构建阶段只打补丁和拷贝，
# 不触发 Rust 编译。用 gnu 而不是 musl：musl 包是静态 PIE，dlopen 不可用，
# 任何插件（包括 rpi install 装的）都加载不了。
# GitHub release 直连超时，下载必须走代理。
#
# OpenCode Zen 的 provider 指向本机 opencode2api 服务，网关本身见
# modules/ai/opencode2api.nix；这里只声明 rpi 侧的模型入口。
{ config, pkgs, lib, userSettings, ... }:

let
  version = "1.2.1";

  # 升级：改 version，再让 nix 报出新的哈希填回 hash。
  rpi = pkgs.stdenv.mkDerivation {
    pname = "rpi";
    inherit version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/bigfish1913/pi-rust/releases/download/v${version}/rpi-v${version}-x86_64-unknown-linux-gnu.tar.gz";
      hash = "sha256-dVOyEqTGlL9YySoGrPTRfyiqf0zLSPbvA305UpnCxg8=";
    };

    # tarball 里 rpi 直接放在顶层，没有版本目录。
    sourceRoot = ".";

    dontConfigure = true;
    dontBuild = true;
    # 已经是 strip 过的二进制，再跑一遍只会变慢。
    dontStrip = true;

    # 官方 gnu 包写死 /lib64/ld-linux 且不带 rpath，靠这个钩子改成 store 里的路径。
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    # 插件（和 rpi 自己）都 NEEDED libgcc_s.so.1。
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];

    installPhase = ''
      runHook preInstall
      install -Dm755 rpi $out/bin/rpi
      install -Dm644 LICENSE $out/share/doc/rpi/LICENSE
      runHook postInstall
    '';

    meta = {
      description = "Rust terminal coding agent";
      homepage = "https://github.com/bigfish1913/pi-rust";
      license = lib.licenses.mit;
      mainProgram = "rpi";
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  # 加载器非递归扫描 ~/.rpi/agent/extensions 下的 .so 并 dlopen，不读安装注册表，
  # 所以把库链进这个目录就是声明式安装。release 清单里给了 tar 和库的 sha256。
  mkPlugin = { name, version, hash, library }: pkgs.stdenvNoCC.mkDerivation {
    pname = "rpi-${name}";
    inherit version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/pi-rust/rpi-extension/releases/download/${name}-v${version}/${name}-${version}-x86_64-unknown-linux-gnu.tar.gz";
      inherit hash;
    };

    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    # 库自己 NEEDED libgcc_s.so.1，宿主进程的 rpath 不会替它解析依赖。
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];

    installPhase = ''
      runHook preInstall
      install -Dm755 ${library} $out/lib/${library}
      runHook postInstall
    '';

    passthru = { inherit library; };
  };

  plugins = [
    (mkPlugin {
      name = "rpi-plan-mode";
      version = "0.2.6";
      hash = "sha256-FWJpuGIR2f8KdhVDepO7VU8+nCQT6klYLMg8cZ4si60=";
      library = "librpi_plan_mode.so";
    })
    (mkPlugin {
      name = "rpi-todo";
      version = "0.3.7";
      hash = "sha256-l4nVZpFQHqWzcDU0jScl8r8U5xl6ysSYDg++j+OZwQg=";
      library = "librpi_todo.so";
    })
    (mkPlugin {
      name = "rpi-ask-user";
      version = "0.1.14";
      hash = "sha256-vZGeWqpd8JjjgjuBVkmXPNkrglzbPSlTOob/iPzg+qU=";
      library = "librpi_ask_user.so";
    })
    (mkPlugin {
      name = "rpi-btw";
      version = "0.1.5";
      hash = "sha256-9loADg5uZz21R9RaMjGF7RAjMomFjGKZE5QrXVD0o5g=";
      library = "librpi_btw.so";
    })
    (mkPlugin {
      name = "rpi-subagents";
      version = "0.1.21";
      hash = "sha256-WL8WZq6SY0o2clnt8RgrPGGuaLaTIXPPBl2oBJ1GCCg=";
      library = "librpi_subagents.so";
    })
    (mkPlugin {
      name = "rpi-background-tasks";
      version = "0.1.6";
      hash = "sha256-GC5QQi4X9L1OcjP5bP2A74pZrEXeunk49mFBCM8/8sY=";
      library = "librpi_background_tasks.so";
    })
    (mkPlugin {
      name = "rpi-edit-diagnostics";
      version = "0.1.6";
      hash = "sha256-oP0OBOgQBW9CwYEf0ReSFm0MQYikuCyA5LX1oSbcteQ=";
      library = "librpi_edit_diagnostics.so";
    })
  ];

  extensions = lib.listToAttrs (map (plugin: {
    name = ".rpi/agent/extensions/${plugin.library}";
    value.source = "${plugin}/lib/${plugin.library}";
  }) plugins);

  cf = import ./cf-models.nix { inherit lib; };
  sub2apiModels = import ./sub2api-models.nix;
  gatewayBase = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}";

  # 这些中转/网关后面的模型按 max_tokens 收输出上限，不认 max_completion_tokens。
  compat = { maxTokensField = "max_tokens"; };

  # rpi 只认 text / image；audio、video、pdf 声明了也没用。
  rpiInput = input: builtins.filter (x: x == "text" || x == "image") input;

  models = {
    # sub2api 必须排在第一位：v1 的 defaultProvider 只认已配置的 models.json key，
    # 没传 --model 时按 providers 声明顺序取第一个可用模型。
    sub2api = {
      name = "sub2api";
      api = "openai-completions";
      baseUrl = "https://sub2api.tail09f287.ts.net/v1";
      apiKey = "!${lib.getExe pkgs.rbw} get sub2api";
      models = map (model: {
        inherit (model) id name;
        contextWindow = model.context;
        maxTokens = model.output;
        input = rpiInput model.input;
        inherit compat;
      }) sub2apiModels;
    };

    cf_gateway = {
      name = "Cloudflare AI Gateway";
      api = "openai-completions";
      baseUrl = "${gatewayBase}/compat";
      apiKey = "!${lib.getExe pkgs.rbw} get cloudflare-aig";
      models = map (model: {
        inherit (model) id name;
        contextWindow = model.context;
        maxTokens = 32768;
        input = if model.vision then [ "text" "image" ] else [ "text" ];
        inherit compat;
      }) cf.models;
    };

    openrouter = {
      name = "OpenRouter (Cloudflare AI Gateway)";
      api = "openai-completions";
      baseUrl = "${gatewayBase}/openrouter";
      apiKey = "!${lib.getExe pkgs.rbw} get cloudflare-aig";
      models = [
        {
          id = "openrouter/free";
          name = "OpenRouter Free Router";
          contextWindow = 131072;
          maxTokens = 32768;
          input = [ "text" ];
          compat = compat;
        }
      ];
    };

    # 飞牛上的 opencode2api 网关。免费模型清单以网关 /v1/models 为准，
    # 这里的元数据只影响 rpi 的上下文/输出预算，实际可用性由网关决定。
    # apiKey 从 rbw 的 fnos-gateway 条目读，值和网关 config.json 的
    # server_keys 一致。
    zen_fnos = {
      name = "OpenCode Zen (fnOS)";
      api = "openai-completions";
      baseUrl = "http://10.144.0.1:10086/v1";
      apiKey = "!${lib.getExe pkgs.rbw} get fnos-gateway";
      models = [
        {
          id = "big-pickle";
          name = "Big Pickle";
          contextWindow = 200000;
          maxTokens = 32000;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "deepseek-v4.1-flash-free";
          name = "DeepSeek V4.1 Flash Free";
          contextWindow = 786432;
          maxTokens = 32000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "flint-v1.1-free";
          name = "Flint V1.1 Free";
          contextWindow = 262144;
          maxTokens = 262144;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "hy4-flash-free";
          name = "HY4 Flash Free";
          contextWindow = 1048576;
          maxTokens = 65536;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "iceman-free";
          name = "Iceman Free";
          contextWindow = 262144;
          maxTokens = 131072;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "mimo-v2.6-flash-free";
          name = "MiMo V2.6 Flash Free";
          contextWindow = 200000;
          maxTokens = 32000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "muse-ember-1.1-free";
          name = "Muse Ember 1.1 Free";
          contextWindow = 1048576;
          maxTokens = 270000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "nemotron-3.5-lightning-free";
          name = "Nemotron 3.5 Lightning Free";
          contextWindow = 262144;
          maxTokens = 262144;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "nemotron-3.5-super-vl-free";
          name = "Nemotron 3.5 Super VL Free";
          contextWindow = 1048576;
          maxTokens = 131072;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "subq-savant-1.4-free";
          name = "SubQ Savant 1.4 Free";
          contextWindow = 4194304;
          maxTokens = 4194304;
          input = [ "text" "image" ];
          inherit compat;
        }
      ];
    };
    # 本机 opencode2api 把 OpenCode Zen 免费层转成 OpenAI 兼容接口。
    # 模型清单与 zen_fnos 保持一致：都以网关 /v1/models 实际暴露的可路由
    # 免费模型为准，官方目录里标零成本但上游已不路由的不列。元数据只影响
    # rpi 的上下文/输出预算，实际可用性由网关决定。
    zen = {
      name = "OpenCode Zen (local)";
      api = "openai-completions";
      baseUrl = "http://127.0.0.1:8080/v1";
      apiKey = "local-key";
      models = [
        {
          id = "big-pickle";
          name = "Big Pickle";
          contextWindow = 200000;
          maxTokens = 32000;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "deepseek-v4.1-flash-free";
          name = "DeepSeek V4.1 Flash Free";
          contextWindow = 786432;
          maxTokens = 32000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "flint-v1.1-free";
          name = "Flint V1.1 Free";
          contextWindow = 262144;
          maxTokens = 262144;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "hy4-flash-free";
          name = "HY4 Flash Free";
          contextWindow = 1048576;
          maxTokens = 65536;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "iceman-free";
          name = "Iceman Free";
          contextWindow = 262144;
          maxTokens = 131072;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "mimo-v2.6-flash-free";
          name = "MiMo V2.6 Flash Free";
          contextWindow = 200000;
          maxTokens = 32000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "muse-ember-1.1-free";
          name = "Muse Ember 1.1 Free";
          contextWindow = 1048576;
          maxTokens = 270000;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "nemotron-3.5-lightning-free";
          name = "Nemotron 3.5 Lightning Free";
          contextWindow = 262144;
          maxTokens = 262144;
          input = [ "text" ];
          inherit compat;
        }
        {
          id = "nemotron-3.5-super-vl-free";
          name = "Nemotron 3.5 Super VL Free";
          contextWindow = 1048576;
          maxTokens = 131072;
          input = [ "text" "image" ];
          inherit compat;
        }
        {
          id = "subq-savant-1.4-free";
          name = "SubQ Savant 1.4 Free";
          contextWindow = 4194304;
          maxTokens = 4194304;
          input = [ "text" "image" ];
          inherit compat;
        }
      ];
    };
  };

  # Nix 的 attrset 会按键名排序，但 rpi 依赖 providers 的声明顺序挑默认模型，
  # 所以这里按列表手工拼 JSON，保证 sub2api 在第一。
  providerOrder = [
    "sub2api"
    "cf_gateway"
    "openrouter"
    "zen"
    "zen_fnos"
  ];
  modelsJson =
    "{\"providers\":{"
    + lib.concatMapStringsSep "," (name: "\"${name}\":" + builtins.toJSON models.${name}) providerOrder
    + "}}";
in
{
  home.packages = [ rpi ];

  # settings.json 由 rpi 自己维护（rpi install 也会写），不纳入 Nix 管理。
  # 插件统一在这里声明：rpi install 往同一目录写同名 .so，会和这些链接冲突。
  home.file = {
    ".rpi/agent/models.json".text = modelsJson;

    # 和 opencode 共用同一份全局指令，避免两边规则漂移。
    ".rpi/agent/AGENTS.md".text = config.xdg.configFile."opencode/AGENTS.md".text;
  } // extensions;

  # settings.json 由 rpi 自己写（主题、模型、思考等级），不能链回仓库：
  # 会让 git 变脏，而 my-switch 会 git add -A 把运行时状态提交进去。
  # 只在缺键时补默认值，用户手动改过的不覆盖。
  #
  # rpi 默认把会话写进项目根的 .rpi/sessions：清理仓库时会丢，也容易被
  # my-switch 提交。sessionDir 固定到 state 目录后，各项目的会话仍按 cwd 分子目录。
  home.activation.rpiSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    settings="$HOME/.rpi/agent/settings.json"
    session_dir="$HOME/.local/state/rpi/sessions"
    if [ ! -f "$settings" ]; then
      printf '{\n  "hideThinkingBlock": true,\n  "sessionDir": "%s",\n  "defaultProvider": "zen",\n  "defaultModel": "deepseek-v4.1-flash-free"\n}\n' "$session_dir" > "$settings"
    else
      tmp="$(mktemp)"
      if ${lib.getExe pkgs.jq} --arg dir "$session_dir" --arg provider "zen" --arg model "deepseek-v4.1-flash-free" '
        (if has("hideThinkingBlock") then . else .hideThinkingBlock = true end)
        | (if has("sessionDir") then . else .sessionDir = $dir end)
        | (if has("defaultProvider") then . else .defaultProvider = $provider end)
        | (if has("defaultModel") then . else .defaultModel = $model end)
      ' "$settings" > "$tmp" 2>/dev/null; then
        cat "$tmp" > "$settings"
      fi
      rm -f "$tmp"
    fi
  '';

}
