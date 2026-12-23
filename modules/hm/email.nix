# modules/hm/email.nix
{ pkgs, userSettings, inputs, ... }:

let
  rbw = "${pkgs.rbw}/bin/rbw";
  rbwGet = name: "${rbw} get ${name} | ${pkgs.coreutils}/bin/tr -d '\\n'";
  ortie = "${pkgs.ortie}/bin/ortie";
  himalayaTui =
    (inputs.himalaya-tui.packages.${pkgs.stdenv.hostPlatform.system}.default).overrideAttrs
      (old: {
        buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.oniguruma ];
        postPatch = (old.postPatch or "") + ''
          substituteInPlace src/tui/update.rs --replace-fail \
            '.position(|m| m.name.eq_ignore_ascii_case("inbox"))' \
            '.position(|m| {
              m.role
                  .as_deref()
                  .is_some_and(|r| r.eq_ignore_ascii_case("inbox"))
                  || m.name.eq_ignore_ascii_case("inbox")
            })'
        '';
      });
in
{
  home.packages = [
    pkgs.himalaya
    pkgs.ortie
    himalayaTui
  ];

  xdg.configFile."himalaya/config.toml".source =
    (pkgs.formats.toml { }).generate "himalaya-config.toml" {
      display-name = userSettings.username;

      accounts = {
        gmail = {
          email = "${userSettings.username}@gmail.com";

          imap = {
            server = "imaps://imap.gmail.com:993";
            sasl.plain = {
              username = "${userSettings.username}@gmail.com";
              password.command = rbwGet "mail_gmail";
            };
          };

          smtp = {
            server = "smtps://smtp.gmail.com:465";
            sasl.plain = {
              username = "${userSettings.username}@gmail.com";
              password.command = rbwGet "mail_gmail";
            };
          };

          mailbox.alias = {
            sent = "[Gmail]/已发邮件";
            drafts = "[Gmail]/草稿";
            trash = "[Gmail]/已删除邮件";
            archive = "[Gmail]/所有邮件";
          };
        };

        foxmail = {
          default = true;
          email = userSettings.email;

          imap = {
            server = "imaps://imap.qq.com:993";
            id.auto = true;
            sasl.plain = {
              username = userSettings.email;
              password.command = rbwGet "mail_foxmail";
            };
          };

          smtp = {
            server = "smtps://smtp.qq.com:465";
            sasl.plain = {
              username = userSettings.email;
              password.command = rbwGet "mail_foxmail";
            };
          };

          mailbox.alias = {
            sent = "Sent Messages";
            drafts = "Drafts";
            trash = "Deleted Messages";
          };

          message.send.save-copy = "sent";
        };

        netease = {
          email = "${userSettings.username}@163.com";

          imap = {
            server = "imaps://imap.163.com:993";
            sasl-ir = false;
            id.auto = true;
            id.fields = {
              name = true;
              version = true;
              vendor = true;
            };
            sasl.login = {
              username = "${userSettings.username}@163.com";
              password.command = rbwGet "mail_netease";
            };
          };

          smtp = {
            server = "smtps://smtp.163.com:465";
            sasl.plain = {
              username = "${userSettings.username}@163.com";
              password.command = rbwGet "mail_netease";
            };
          };

          mailbox.alias = {
            sent = "已发送";
            drafts = "草稿箱";
            trash = "已删除";
            junk = "垃圾邮件";
          };

          message.send.save-copy = "sent";
        };

        outlook = {
          email = "${userSettings.username}@outlook.com";

          msgraph.auth.token.command = [ ortie "token" "show" "-a" "microsoft-graph" ];
        };
      };
    };

  xdg.configFile."ortie/config.toml".source =
    (pkgs.formats.toml { }).generate "ortie-config.toml" {
      accounts.microsoft-graph = {
        client-id = "ba9b19e1-973e-4d7c-aed9-848bd2fee385";

        endpoints = {
          authorization = "https://login.microsoftonline.com/common/oauth2/v2.0/authorize";
          token = "https://login.microsoftonline.com/common/oauth2/v2.0/token";
          redirection = "http://localhost:53682";
        };

        scopes = [
          "offline_access"
          "https://graph.microsoft.com/Mail.ReadWrite"
          "https://graph.microsoft.com/Mail.Send"
        ];

        auto-refresh = true;

        storage = {
          read.command = [ rbw "get" "ortie/microsoft-graph" ];
          write.command = [ rbw "edit" "ortie/microsoft-graph" "--field" "password" ];
        };
      };
    };

  programs.rbw = {
    enable = true;
    settings = {
      email = "${userSettings.username}@outlook.com";
      pinentry = pkgs.pinentry-curses;
      lock_timeout = 86400;
    };
  };
}
