# modules/hm/herdr.nix
{ config, pkgs, ... }:
{
  programs.herdr = {
    enable = true;
    settings = {
      theme = {
        name = "terminal";
      };
      onboarding = false;

      ui = {
        confirm_close = false;
        prompt_new_tab_name = false;
        toast.clipboard.enabled = false;
        sound.enabled = false;
        sidebar_width = 20;
      };
    };   
  };

  # rpi 不是 herdr 内置 agent，靠 HERDR_AGENT=pi 借用 pi 的规则；
  # 这里补上 rpi 实际的进度行（Working… + 耗时），否则一直显示 idle。
  xdg.configFile."herdr/agent-detection/pi.toml".text = ''
    id = "pi"
    version = "2026.12.07.1"
    min_engine_version = 1
    updated_at = "2026-12-07T00:00:00Z"
    aliases = ["herdr:pi"]

    [[rules]]
    id = "working_literal"
    state = "working"
    priority = 100
    region = "whole_recent"
    visible_working = true
    any = [
      { contains = ["Working..."] },
      { line_regex = ['^[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] Working$'] },
    ]

    [[rules]]
    id = "working_border"
    state = "working"
    priority = 100
    region = "bottom_non_empty_lines(12)"
    visible_working = true
    any = [
      { line_regex = ['^─+ [⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] Working ─+$'] },
      { line_regex = ['^[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] Working$'] },
      { line_regex = ['^─+ [⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏] Working…( [0-9]+s)? ─+$'] },
    ]
  '';

  home.packages = [
    (pkgs.writeShellScriptBin "herdr-ai" ''
      exec ${pkgs.foot}/bin/footclient \
        --app-id=herdr-ai \
        -e herdr "$@"
    '')
  ];
}
