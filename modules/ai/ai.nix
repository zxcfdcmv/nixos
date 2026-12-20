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

  # exa MCP 免密钥、直连稳定；mwmbl 解析不稳，仅作兜底。
  wsearch = pkgs.writeShellApplication {
    name = "wsearch";
    runtimeInputs = with pkgs; [ curl jq coreutils gawk ];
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

      exa_search() {
        local n="$1" chars="$2" body
        body=$(jq -nc --arg q "$query" --argjson n "$n" '{jsonrpc:"2.0",id:1,method:"tools/call",params:{name:"web_search_exa",arguments:{query:$q,objective:"find relevant pages answering the query",numResults:$n}}}')
        curl -fsS -m 25 -X POST https://mcp.exa.ai/mcp \
          -H 'content-type: application/json' \
          -H 'accept: application/json, text/event-stream' -d "$body" |
          sed -n 's/^data: //p' |
          jq -r 'select(.result != null) | .result.content[0].text' |
          awk -v max="$n" -v chars="$chars" -F: '
            /^Title: /{t=substr($0,8); next}
            /^URL: /{u=substr($0,6); next}
            /^Highlights:/{inhl=1; next}
            /^---$/{ if(t!="") printf "%s\n%s\n%s\n\n", t, u, snip; t="";u="";snip="";inhl=0; c++; if(c>=max) exit; next}
            inhl { line=$0; gsub(/[[:space:]]+/," ",line); if(length(snip)<chars) snip=snip line }
            END { if(t!="" && c<max) printf "%s\n%s\n%s\n", t, u, snip }
          '
      }

      mwmbl_search() {
        local encoded body
        encoded=$(jq -rn --arg s "$query" '$s|@uri')
        body=$(curl -fsS -m 20 "https://api.mwmbl.org/api/v1/search/?s=$encoded") || return 1
        printf '%s' "$body" | jq -r '
          .[:8][]
          | "\(.title | map(.value) | join(""))\n\(.url)\n\(.extract | map(.value) | join("") | gsub("\\s+"; " "))\n"
        '
      }

      if [[ $deep -eq 1 ]]; then
        if exa_search 15 500; then exit 0; fi
      else
        if exa_search 8 240; then exit 0; fi
      fi
      echo "exa MCP failed, falling back to mwmbl" >&2
      mwmbl_search || { echo "all search backends failed" >&2; exit 1; }
      exit 0
    '';
  };

  # 本机直连多数站点超时，统一走自建 cf-proxy；密码是自建代理的访问码。
  wfetch = pkgs.writeShellApplication {
    name = "wfetch";
    runtimeInputs = with pkgs; [ curl pandoc coreutils gnugrep ];
    text = ''
      if [[ $# -lt 1 ]]; then
        echo "usage: wfetch <url> [lines]" >&2
        exit 2
      fi
      lines="''${2:-120}"
      pw=946800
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
