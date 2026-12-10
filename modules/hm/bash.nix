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

      # fullscreen 走备用屏，Ctrl+O 折叠工具输出、Ctrl+T 隐藏思考块才能重绘；
      # regular 模式下已打印的行收不回去，只能滚到底。
      # herdr 只认内置 agent，在 herdr 里再借用 pi 的屏幕规则识别。
      rpi() {
        if [[ ''${HERDR_ENV:-0} == 1 ]]; then
          HERDR_AGENT=pi command rpi --tui-mode fullscreen "$@"
        else
          command rpi --tui-mode fullscreen "$@"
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
