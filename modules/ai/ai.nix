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
  ];

  # agent-browser 默认用 Edge；headless 由 --headless 控制。
  home.sessionVariables = {
    AGENT_BROWSER_ENGINE = "chrome";
    AGENT_BROWSER_EXECUTABLE_PATH = lib.getExe pkgs.microsoft-edge;
    CTX7_TELEMETRY_DISABLED = "1";
    # rpi 只编了 X11 剪贴板后端，在 Wayland（herdr 里）拿不到剪贴板，
    # 强制走 OSC52 由终端转发。
    PI_CLIPBOARD_OSC52 = "1";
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
