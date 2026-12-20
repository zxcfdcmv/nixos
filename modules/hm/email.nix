# modules/hm/email.nix
{ config, pkgs, userSettings, ... }:

let
  rbw = "${pkgs.rbw}/bin/rbw";
  rbwGet = name: "${rbw} get ${name} | ${pkgs.coreutils}/bin/tr -d '\\n'";
  ortie = "${pkgs.ortie}/bin/ortie";

  hmail = pkgs.writeShellApplication {
    name = "hmail";
    runtimeInputs = [ pkgs.himalaya pkgs.jq pkgs.coreutils ];
    text = ''
      set -u

      usage() {
        cat <<'EOF'
用法: hmail [himalaya envelope list 选项]

默认列出 foxmail 收件箱，终端里输入编号即可阅读对应邮件。
选项:
  -a, --account <NAME>    账户 (gmail/foxmail/netease/outlook)
  -m, --mailbox <NAME>    邮箱或角色 (inbox/sent/drafts/trash/...)
  -p, --page <N>          页码
  -s, --page-size <N>     每页数量
  -r, --recipient         显示收件人而不是发件人
  -h, --help              显示帮助

示例:
  hmail
  hmail -a outlook
  hmail -a netease -m sent
EOF
      }

      account_args=()
      mailbox_args=()
      list_args=()

      while [ "$#" -gt 0 ]; do
        case "$1" in
          -a|--account)
            [ "$#" -ge 2 ] || { echo "缺少参数: $1" >&2; exit 2; }
            account_args+=("$1" "$2")
            shift 2
            ;;
          --account=*)
            account_args+=("$1")
            shift
            ;;
          -m|--mailbox)
            [ "$#" -ge 2 ] || { echo "缺少参数: $1" >&2; exit 2; }
            mailbox_args+=("$1" "$2")
            shift 2
            ;;
          --mailbox=*)
            mailbox_args+=("$1")
            shift
            ;;
          -p|--page|-s|--page-size)
            [ "$#" -ge 2 ] || { echo "缺少参数: $1" >&2; exit 2; }
            list_args+=("$1" "$2")
            shift 2
            ;;
          --page=*|--page-size=*)
            list_args+=("$1")
            shift
            ;;
          -r|--recipient)
            list_args+=("$1")
            shift
            ;;
          --has-attachment)
            list_args+=("$1")
            shift
            ;;
          -h|--help)
            usage
            exit 0
            ;;
          *)
            echo "未知参数: $1" >&2
            usage >&2
            exit 2
            ;;
        esac
      done

      ids=()

      render() {
        local json count idx flags date_raw from subject id date_local
        json=$(himalaya envelope list --json "''${account_args[@]}" "''${mailbox_args[@]}" "''${list_args[@]}") || return $?
        count=$(jq '.envelopes | length' <<<"$json")
        ids=()

        if [ "$count" -eq 0 ]; then
          echo "没有邮件。"
          return 0
        fi

        printf '  %s  %-3s  %s\n' '#' 'FL' '时间              发件人 — 主题'
        while IFS=$'\t' read -r idx flags date_raw from subject id; do
          ids+=("$id")
          date_local=$(date -d "$date_raw" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' "$date_raw")
          printf '  %s  %-3s  %s  %s — %s\n' "$idx" "$flags" "$date_local" "$from" "$subject"
        done < <(jq -r '
          def clean: gsub("[\r\n\t]+"; " ");
          .envelopes | to_entries[] |
          [
            (.key + 1),
            ([.value.flags[]? | .iana] as $f |
              (if ($f | index("seen")) then " " else "*" end)
              + (if ($f | index("answered")) then "R" else " " end)
              + (if ($f | index("flagged")) then "!" else " " end)),
            (.value.date // ""),
            ([.value.from[]? | (.name // .email // "") | select(length > 0)] | join(", ") | clean),
            ((.value.subject // "") | clean),
            .value.id
          ] | @tsv
        ' <<<"$json")
      }

      render || exit $?

      if [ ! -t 0 ]; then
        exit 0
      fi

      while :; do
        printf '\n选择编号阅读（r 刷新，q 退出）: '
        if ! IFS= read -r choice; then
          printf '\n'
          exit 0
        fi

        case "$choice" in
          q|Q)
            exit 0
            ;;
          r|R)
            render || exit $?
            continue
            ;;
          "")
            continue
            ;;
        esac

        if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "''${#ids[@]}" ]; then
          echo "无效编号，请输入 1-''${#ids[@]}" >&2
          continue
        fi

        printf '\n──── 邮件 %s ────\n' "$choice"
        if ! himalaya message read "''${account_args[@]}" "''${mailbox_args[@]}" "''${ids[choice - 1]}"; then
          echo "读取邮件失败" >&2
        fi
        printf '\n──── 邮件 %s 结束 ────\n' "$choice"
      done
    '';
  };
in
{
  home.packages = [ pkgs.himalaya pkgs.ortie hmail ];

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

  programs.aerc = {
    enable = true;

    extraConfig = {
      general = {
        unsafe-accounts-conf = true;
        editor = "hx";
        default-save-path = "${config.xdg.dataHome}/mail/attachments";
      };
      
      ui = {
        sidebar-width = 30;
        mouse-enabled = false;
        index-format = "%4C %Z %D %-17.17n %s";
        timestamp-format = "01-02 15:04";
      };
      
      filters = {
        "text/plain" = "colorize";
        "text/html" = "${pkgs.w3m}/bin/w3m -T text/html -dump";
      };
    };
  };

  accounts.email.accounts = {
    # ========== Gmail ==========
    gmail = {
      address = "${userSettings.username}@gmail.com";
      userName = "${userSettings.username}@gmail.com";
      realName = userSettings.username;
      
      aerc = {
        enable = true;
        extraAccounts = {
          source = "imaps://${userSettings.username}%40gmail.com@imap.gmail.com:993";
          source-cred-cmd = rbwGet "mail_gmail";
          outgoing = "smtps+plain://${userSettings.username}%40gmail.com@smtp.gmail.com:465";
          outgoing-cred-cmd = rbwGet "mail_gmail";

          folders-inbox = "INBOX";
          folders-sent = "[Gmail]/Sent Mail";
          folders-trash = "[Gmail]/Trash";
          folders-draft = "[Gmail]/Drafts";
          folders-archive = "[Gmail]/All Mail";          

          default = "INBOX";
          signature-cmd = "echo '-- ${userSettings.username}'";
        };
      };
    };

    # ========== Outlook ==========
    outlook = {
      address = "${userSettings.username}@outlook.com";
      userName = "${userSettings.username}@outlook.com";
      realName = userSettings.username;
      
      aerc = {
        enable = true;
        extraAccounts = {
          source = "imaps://${userSettings.username}%40outlook.com@outlook.office365.com:993";
          source-cred-cmd = rbwGet "mail_outlook";
          # outgoing = "smtps+plain://${userSettings.username}%40outlook.com@smtp.office365.com:587";
          # outgoing = "smtp+starttls://${userSettings.username}%40outlook.com@smtp.office365.com:587";
          outgoing = "smtp+starttls://${userSettings.username}%40outlook.com@smtp.office365.com:587?auth=login";
          outgoing-cred-cmd = rbwGet "mail_outlook";

          folders-inbox = "INBOX";
          folders-sent = "Sent";
          folders-trash = "Deleted";
          folders-draft = "Drafts";
          folders-archive = "Archive";         
          
          default = "INBOX";
          signature-cmd = "echo '-- ${userSettings.username}'";
        };
      };
    };

    # ========== Foxmail (QQ邮箱) ==========
    foxmail = {
      address = userSettings.email;
      userName = userSettings.email;
      realName = userSettings.username;
      primary = true;
      aerc = {
        enable = true;
        extraAccounts = {
          source = "imaps://${userSettings.username}%40foxmail.com@imap.qq.com:993";
          source-cred-cmd = rbwGet "mail_foxmail";
          outgoing = "smtps+plain://${userSettings.username}%40foxmail.com@smtp.qq.com:465";
          outgoing-cred-cmd = rbwGet "mail_foxmail";

          folders-inbox = "INBOX";
          folders-sent = "Sent Messages";
          folders-trash = "Deleted Messages";
          folders-draft = "Drafts";         

          default = "INBOX";
          signature-cmd = "echo '-- ${userSettings.username}'";
        };
      };
    };

    # ========== 163 邮箱 ==========
    netease = {
      address = "${userSettings.username}@163.com";
      userName = "${userSettings.username}@163.com";
      realName = userSettings.username;
      
      aerc = {
        enable = true;
        extraAccounts = {
          source = "imaps://${userSettings.username}%40163.com@imap.163.com:993";
          source-cred-cmd = rbwGet "mail_netease";
          # 163 SMTP 端口 465 或 994
          outgoing = "smtps+plain://${userSettings.username}%40163.com@smtp.163.com:465";
          outgoing-cred-cmd = rbwGet "mail_netease";

          folders-inbox = "INBOX";
          folders-sent = "Sent Messages";
          folders-trash = "Deleted Messages";
          folders-draft = "Drafts";          

          default = "INBOX";
          signature-cmd = "echo '-- ${userSettings.username}'";
        };
      };
    };
  };
}
