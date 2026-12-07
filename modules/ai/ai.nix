{ config, pkgs, lib, inputs, userSettings, ... }:
let
  # CF AI Gateway 的模型 / 动态路由定义（ai.nix、opencode.nix、rpi.nix 共用）。
  cf = import ./cf-models.nix { inherit lib; };
  cfFavoriteModels =
    map (model: { provider = "cf_gateway"; model = model.id; }) cf.models
    ++ [ { provider = "openrouter"; model = "openrouter/free"; } ];
  cfAvailableModels = map (model: {
    name = model.id;
    display_name = model.name;
    max_tokens = model.context;
  }) cf.models;

  # rpi 自带的 rpi-websearch 只查 DuckDuckGo 摘要和 GitHub API，两个地址在本机都不通。
  # mwmbl 是免密钥的开源搜索，直连可用；--deep 走 opencode 本地 service（exa 后端，质量更好）。
  wsearch = pkgs.writeShellApplication {
    name = "wsearch";
    runtimeInputs = with pkgs; [ curl jq coreutils opencode ];
    text = ''
      deep=0
      if [[ ''${1:-} == "--deep" ]]; then
        deep=1
        shift
      fi
      if [[ $# -eq 0 ]]; then
        echo "usage: wsearch [--deep] <query>" >&2
        exit 2
      fi
      query="$*"
      encoded=$(jq -rn --arg s "$query" '$s|@uri')

      if [[ $deep -eq 0 ]]; then
        body=$(curl -fsS -m 20 "https://api.mwmbl.org/api/v1/search/?s=$encoded")
        printf '%s' "$body" | jq -r '
          .[:8][]
          | "\(.title | map(.value) | join(""))\n\(.url)\n\(.extract | map(.value) | join("") | gsub("\\s+"; " "))\n"
        '
        exit 0
      fi

      # 复用正在运行的 service；没有就临时起一个隔离实例，查完销毁。
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode/service.json"
      tmp=""
      if ! { [[ -f $state ]] && kill -0 "$(jq -r .pid "$state" 2>/dev/null)" 2>/dev/null; }; then
        tmp=$(mktemp -d)
        XDG_STATE_HOME=$tmp setsid opencode serve --service --port 0 >/dev/null 2>&1 &
        pid=$!
        state="$tmp/opencode/service.json"
        # timeout 之类的外部信号不会触发 EXIT，显式转一次，避免留下临时 service。
        cleanup() {
          kill "$pid" 2>/dev/null || true
          rm -rf "$tmp"
        }
        trap cleanup EXIT
        trap 'exit 130' INT TERM
      fi

      for _ in $(seq 1 20); do
        [[ -f $state ]] || { sleep 1; continue; }
        url=$(jq -r .url "$state")
        pw=$(jq -r .password "$state")
        # provider 目录是异步拉的，早问会报 provider not found。
        [[ $(curl -s -m 3 -u "opencode:$pw" "$url/api/websearch/provider" | jq -r '.data | length' 2>/dev/null) -gt 0 ]] && break
        sleep 1
      done

      payload=$(jq -nc --arg q "$query" '{query: $q, providerID: "exa"}')
      curl -fsS -m 60 -u "opencode:$pw" -H 'content-type: application/json' -d "$payload" "$url/api/websearch" |
        jq -r '.data.results[:8][] | "\(.title)\n\(.url)\n\(.content // "" | gsub("\\s+"; " ") | .[0:300])\n"'
    '';
  };

  # 本机直连多数站点超时，统一走自建 cf-proxy；密码从 rbw 读，不写进仓库。
  wfetch = pkgs.writeShellApplication {
    name = "wfetch";
    runtimeInputs = with pkgs; [ curl pandoc rbw coreutils gnugrep ];
    text = ''
      if [[ $# -lt 1 ]]; then
        echo "usage: wfetch <url> [lines]" >&2
        exit 2
      fi
      lines="''${2:-120}"
      pw="''${CF_PROXY_PASSWORD:-}"
      if [[ -z $pw ]]; then
        pw=$(rbw get cf-proxy 2>/dev/null) || true
      fi
      if [[ -z $pw ]]; then
        echo "wfetch: 设置 CF_PROXY_PASSWORD 或在 rbw 里存 cf-proxy 条目" >&2
        exit 1
      fi
      # prx 返回的是带 JS 外壳的页面，原文以 base64 放在末尾，浏览器靠脚本还原。
      # 直接把 base64 解开再转文本；非 HTML（JSON 等）没有外壳，原样交给 pandoc。
      raw=$(mktemp)
      tmp=$(mktemp)
      trap 'rm -f "$raw" "$tmp"' EXIT
      curl -fsSL --max-redirs 5 -m 40 -b "__PROXY_PWD__=$pw" "https://prx.wha1e.dpdns.org/$1" -o "$raw"
      if grep -q clientMain "$raw"; then
        b64=$(grep -oE '"[A-Za-z0-9+/=]{200,}"' "$raw" | tail -n 1 | tr -d '"')
        printf '%s' "$b64" | base64 -d > "$tmp" 2>/dev/null || cp "$raw" "$tmp"
      else
        cp "$raw" "$tmp"
      fi
      pandoc -f html -t plain --wrap=none "$tmp" 2>/dev/null | head -n "$lines"
    '';
  };

in
{
  imports = [ inputs.agent-skills.homeManagerModules.default ];

  home.packages = with pkgs; [
    agent-browser
    uv
    # 任意文档 → Markdown（读取 PDF/Office/EPUB 等）
    markitdown
    # Markdown ↔ docx/pptx 转换
    pandoc
    # 库文档查询
    ctx7
    # 代码结构搜索（sg 是 setgroups 包装器，只能用全名）
    ast-grep
    yq-go
    sd
    wsearch
    wfetch
  ];

  # agent-browser 默认用 Edge；headless 由 --headless 控制。
  home.sessionVariables = {
    AGENT_BROWSER_ENGINE = "chrome";
    AGENT_BROWSER_EXECUTABLE_PATH = lib.getExe pkgs.microsoft-edge;
    CTX7_TELEMETRY_DISABLED = "1";
  };

  # uv/uvx 默认从 files.pythonhosted.org 下载 wheel，这个 CDN 在国内经常
  # 只有几 KB/s 甚至连接超时。固定清华镜像后 uvx 首次解析/下载也能在几秒内完成。
  xdg.configFile."uv/uv.toml".text = ''
    [[index]]
    url = "https://pypi.tuna.tsinghua.edu.cn/simple"
    default = true
  '';

  programs = {
    agent-skills = {
      enable = true;
      sources = {
        anthropic = {
          input = "anthropic-skills";
          subdir = "skills";
        };
        find-skills = {
          input = "find-skills";
          subdir = "skills";
        };
        agent-browser = {
          input = "agent-browser";
          subdir = "skills";
        };
        mattpocock-productivity = {
          input = "mattpocock-skills";
          subdir = "skills/productivity";
        };
        mattpocock-engineering = {
          input = "mattpocock-skills";
          subdir = "skills/engineering";
        };
      };
      skills.enable = [
        # anthropic
        "docx"
        "pdf"
        "xlsx"
        "pptx"
        "skill-creator"

        # vercel-labs
        "find-skills"
        "agent-browser"

        # mattpocock
        "grill-me"
        "grilling"
        "handoff"
        "grill-with-docs"
        "wait-what"
        "diagnosing-bugs"
        "wizard"
        "tdd"
        "wayfinder"
        "to-spec"
        "writing-for-agents"
        "triage"
      ];
      targets = {
        agents.enable = true;
        # rpi 从 ~/.rpi/agent/skills 发现 skills
        rpi = {
          dest = "$HOME/.rpi/agent/skills";
          enable = true;
        };
      };
    };

    zed-editor = {
      enable = true;
      enableMcpIntegration = false;
      extensions = [
        "nix"
        "sql"
        "html"
        "toml"
        "go"
      ];
      userSettings = {
        # ui_font_family = "Maple Mono NF CN";
        ui_font_size = lib.mkForce 16;
        # buffer_font_family = "Maple Mono NF CN";
        buffer_font_size = lib.mkForce 16;
        # theme = {
        #   mode = "system";
        #   dark = "one Dark";
        #   light = "one Light";
        # };
        terminal = {
          env = { TERM = "footclient"; };
          # font_family = "Maple Mono NF CN";
          # font_size = 16;
          shell = "system";
        };
        autosave = "on_focus_change";
        load_direnv = "shell_hook";
        # Go：用 nixpkgs 里的 gopls，别让扩展自己下载一份
        lsp = {
          gopls = {
            binary.path = "${pkgs.gopls}/bin/gopls";
            initialization_options = {
              usePlaceholders = true;
              completeUnimported = true;
              # staticcheck 已经由 golangci-lint 跑，gopls 这边开诊断即可
              staticcheck = true;
            };
          };
        };
        languages = {
          Go = {
            format_on_save = "on";
            formatter = "language_server";
            hard_tabs = true;
          };
        };
        telemetry = {
          diagnostics = false;
          metrics = false;
        };
        agent_servers = {
          "OpenCode (Nix)" = {
            command = "${config.programs.opencode.package}/bin/opencode";
            args = [ "acp" ];
            type = "custom";
          };
        };
        agent = {
          favorite_models = cfFavoriteModels;
        };
        language_models = {
          openai_compatible = {
            cf_gateway = {
              api_url = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}/compat";
              available_models = cfAvailableModels;
            };
          };
          open_router = {
            api_url = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}/openrouter";
            available_models = [
              {
                name = "openrouter/free";
                display_name = "OpenRouter Free Router";
                max_tokens = 131072;
              }
            ];
          };
        };
      };
      mutableUserSettings = true;
    };

  };
}
