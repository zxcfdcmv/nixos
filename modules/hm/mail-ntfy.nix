# modules/hm/mail-ntfy.nix
{
  config,
  pkgs,
  lib,
  ...
}:
let
  script = pkgs.writers.writePython3Bin "mail-ntfy-raw" {
    doCheck = false;
  } (builtins.readFile ../../assets/scripts/mail-ntfy.py);

  mailNtfy = pkgs.writeShellScriptBin "mail-ntfy" ''
    export PATH="${config.home.profileDirectory}/bin:${
      lib.makeBinPath [
        pkgs.himalaya
        pkgs.foot
        pkgs.fuzzel
        pkgs.libnotify
        pkgs.python3
      ]
    }:$PATH"
    export MAIL_NTFY_HIMALAYA="${pkgs.himalaya}/bin/himalaya"
    export MAIL_NTFY_FOOTCLIENT="${pkgs.foot}/bin/footclient"
    export MAIL_NTFY_FUZZEL="${pkgs.fuzzel}/bin/fuzzel"
    export MAIL_NTFY_NOTIFY_SEND="${pkgs.libnotify}/bin/notify-send"
    export MAIL_NTFY_PYTHON="${pkgs.python3}/bin/python3"
    exec ${script}/bin/mail-ntfy-raw "$@"
  '';
in
{
  home.packages = [ mailNtfy ];

  systemd.user.services.mail-ntfy = {
    Unit = {
      Description = "Subscribe to mail ntfy notifications";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${mailNtfy}/bin/mail-ntfy watch";
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
