{ config, pkgs, lib, userSettings, ... }:
{
  programs.bash = {
    enable = true;
    enableCompletion = true;
    bashrcExtra = ''
      export PATH="$PATH:$HOME/bin:$HOME/.local/bin"

      # rpi 只编了 X11 剪贴板后端；Wayland 下靠 OSC52 由终端转发。
      # sessionVariables 只进 login shell，herdr 的 pane 是非 login shell，必须放这里。
      export PI_CLIPBOARD_OSC52=1

      # Linux 默认 fullscreen 走 alt-screen，终端自己的回滚缓冲没有内容；
      # 固定 regular 模式让滚轮和终端滚动条照常可用。
      # herdr 只认内置 agent，在 herdr 里再借用 pi 的屏幕规则识别。
      rpi() {
        if [[ ''${HERDR_ENV:-0} == 1 ]]; then
          HERDR_AGENT=pi command rpi --tui-mode regular "$@"
        else
          command rpi --tui-mode regular "$@"
        fi
      }
    '';
    initExtra = ''
      export LC_MESSAGES="en_US.UTF-8"
    '';
    shellAliases = {
      rg   = "rg --hidden --smart-case";
      cat  = "bat -pp";
      ls   = "eza --group-directories-first --git";
      ll   = "eza --group-directories-first --git --long --icons=auto";
      l    = "eza --group-directories-first --git --long --icons=auto";
      tree = "eza --group-directories-first --git --icons=auto -T";
      du   = "dust";

      kubectl = "sudo -E kubectl";
      my-clean = "cd ${userSettings.dotfilesDir} && nh clean all && nh os boot .";
      kanata = "sudo -E kanata -c";
    };
  };
}
