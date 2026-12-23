#!/usr/bin/env python3
import argparse
import base64
import http.client
import json
import os
import re
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ACCOUNTS = {"gmail", "foxmail", "netease", "outlook"}
HISTORY_LIMIT = 100
DEFAULT_SERVER = "https://ntfy.sh"


def state_dir():
    root = os.environ.get("XDG_STATE_HOME")
    base = Path(root) if root else Path.home() / ".local" / "state"
    return base / "mail-ntfy"


def config_dir():
    root = os.environ.get("XDG_CONFIG_HOME")
    base = Path(root) if root else Path.home() / ".config"
    return base / "mail-ntfy"


def topic_file():
    return Path(os.environ.get("MAIL_NTFY_TOPIC_FILE", config_dir() / "topic"))


def read_topic():
    topic = os.environ.get("MAIL_NTFY_TOPIC", "").strip()
    if topic:
        return topic
    path = topic_file()
    if not path.exists():
        raise RuntimeError(f"ntfy topic 未配置: {path}")
    return path.read_text(encoding="utf-8").strip()


def atomic_write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)


def read_cursor():
    path = state_dir() / "cursor"
    return path.read_text(encoding="utf-8").strip() if path.exists() else ""


def write_cursor(message_id):
    atomic_write(state_dir() / "cursor", message_id + "\n")


def load_history():
    path = state_dir() / "history.jsonl"
    if not path.exists():
        return []
    records = []
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(item, dict):
            records.append(item)
    return records[-HISTORY_LIMIT:]


def save_history(records):
    lines = [json.dumps(item, ensure_ascii=False) for item in records[-HISTORY_LIMIT:]]
    atomic_write(state_dir() / "history.jsonl", "\n".join(lines) + ("\n" if lines else ""))


def b64url_decode(value):
    padding = "=" * (-len(value) % 4)
    try:
        return base64.urlsafe_b64decode(value + padding).decode("utf-8")
    except (ValueError, UnicodeDecodeError):
        return ""


def metadata_from_notification(event):
    click = event.get("click") or ""
    try:
        parsed = urllib.parse.urlparse(click)
    except ValueError:
        parsed = None
    account = ""
    message_id = ""
    if parsed and parsed.scheme == "himalaya":
        query = urllib.parse.parse_qs(parsed.query)
        account = query.get("account", [""])[0]
        message_id = b64url_decode(query.get("mid", [""])[0])
    title = str(event.get("title") or "邮件通知")
    message = str(event.get("message") or "")
    if account not in ACCOUNTS:
        account = ""
        subject = title
    else:
        subject = re.sub(rf"^\[{re.escape(account)}\]\s*", "", title, count=1)
    first, separator, rest = message.partition("\n")
    if separator:
        sender = first
        summary = rest
    else:
        sender = message
        summary = ""
    return {
        "id": str(event.get("id") or ""),
        "time": int(event.get("time") or time.time()),
        "account": account,
        "mid": message_id,
        "title": title,
        "subject": subject,
        "sender": sender,
        "summary": summary,
        "message": message,
    }


def show_notification(record):
    command = [
        os.environ.get("MAIL_NTFY_NOTIFY_SEND", "notify-send"),
        "--app-name=mail-ntfy",
        "--urgency=normal",
        "--expire-time=30000",
        "--action=default=打开邮件",
        "--wait",
        record["title"],
        record["message"],
    ]
    try:
        result = subprocess.run(command, capture_output=True, text=True)
    except OSError as error:
        print(f"notify-send failed: {error}", file=sys.stderr, flush=True)
        return
    if result.returncode == 0 and result.stdout.strip() == "default":
        launch(record)


def launch(record):
    account = record.get("account", "")
    if account and account not in ACCOUNTS:
        return
    args = [
        "open",
        account,
        record.get("mid", ""),
        record.get("subject", ""),
        record.get("sender", ""),
    ]
    command = [
        os.environ.get("MAIL_NTFY_FOOTCLIENT", "footclient"),
        "-E",
        "-a",
        "mail-ntfy",
        "-e",
        os.environ.get("MAIL_NTFY_PYTHON", sys.executable),
        os.path.abspath(__file__),
        *args,
    ]
    try:
        subprocess.run(command, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"footclient failed: {error}", file=sys.stderr, flush=True)
        notify_error(f"无法打开终端: {error}")


def notify_error(message):
    command = [
        os.environ.get("MAIL_NTFY_NOTIFY_SEND", "notify-send"),
        "--app-name=mail-ntfy",
        "--urgency=normal",
        "--expire-time=15000",
        "邮件通知",
        message,
    ]
    try:
        subprocess.run(command, check=False)
    except OSError:
        pass


def handle_message(event):
    record = metadata_from_notification(event)
    history = load_history()
    history.append(record)
    save_history(history)
    threading.Thread(target=show_notification, args=(record,), daemon=True).start()


def watch(args):
    topic = read_topic()
    server = os.environ.get("MAIL_NTFY_SERVER", DEFAULT_SERVER).rstrip("/")
    cursor = read_cursor()
    if not cursor:
        cursor = str(int(time.time()))
        write_cursor(cursor)
    while True:
        url = f"{server}/{urllib.parse.quote(topic, safe='')}/json?since={urllib.parse.quote(cursor, safe='')}"
        request = urllib.request.Request(url, headers={"User-Agent": "mail-ntfy"})
        try:
            with urllib.request.urlopen(request, timeout=90) as response:
                for raw in response:
                    line = raw.strip()
                    if not line:
                        continue
                    try:
                        event = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if event.get("event") != "message":
                        continue
                    message_id = str(event.get("id") or "")
                    if not message_id or message_id == cursor:
                        continue
                    handle_message(event)
                    cursor = message_id
                    write_cursor(cursor)
        except urllib.error.HTTPError as error:
            print(f"ntfy subscription HTTP error: {error}", file=sys.stderr, flush=True)
            time.sleep(5)
        except (ssl.SSLError, http.client.HTTPException, OSError):
            time.sleep(1)
        except Exception as error:
            print(f"ntfy subscription error: {error}", file=sys.stderr, flush=True)
            time.sleep(5)


def format_history(record, index):
    timestamp = time.strftime("%m-%d %H:%M", time.localtime(record.get("time", 0)))
    account = record.get("account") or ""
    subject = re.sub(r"\s+", " ", record.get("subject") or "(无主题)").strip()
    sender = re.sub(r"\s+", " ", record.get("sender") or "").strip()
    prefix = f"{account} " if account else ""
    label = f"{timestamp} {prefix}{sender} — {subject}"
    return f"{index:03d} {label}"


def history(args):
    records = list(reversed(load_history()))
    if not records:
        notify_error("没有邮件历史")
        return
    lines = [format_history(record, index) for index, record in enumerate(records)]
    command = [
        os.environ.get("MAIL_NTFY_FUZZEL", "fuzzel"),
        "--dmenu",
        "--prompt",
        "邮件历史> ",
        "--lines",
        "10",
        "--width",
        "80",
    ]
    try:
        result = subprocess.run(
            command,
            input="\n".join(lines),
            capture_output=True,
            text=True,
        )
    except OSError as error:
        notify_error(f"fuzzel failed: {error}")
        return
    if result.returncode != 0:
        return
    selected = result.stdout.strip()
    if not selected:
        return
    token = selected.split(" ", 1)[0]
    try:
        index = int(token)
    except ValueError:
        return
    if 0 <= index < len(records):
        launch(records[index])


def text_of(value):
    if isinstance(value, str):
        return value
    if isinstance(value, list):
        return " ".join(text_of(item) for item in value)
    if isinstance(value, dict):
        return " ".join(
            str(item)
            for key in ("name", "addr", "address", "email")
            if (item := value.get(key))
        ).strip() or " ".join(text_of(item) for item in value.values())
    return ""


def find_envelopes(payload):
    found = []

    def walk(value):
        if isinstance(value, list):
            for item in value:
                walk(item)
        elif isinstance(value, dict):
            if "id" in value and ("subject" in value or "from" in value):
                found.append(value)
            else:
                for item in value.values():
                    walk(item)

    walk(payload)
    return found


def normalize_text(value):
    text = re.sub(r"^(?:\s*(?:re|fw|fwd|回复|转发)\s*[:：]\s*)+", "", value, flags=re.I).lower()
    return re.sub(r"\s+", " ", text).strip()


def parse_message_id(raw_bytes):
    header_end = raw_bytes.find(b"\r\n\r\n")
    if header_end == -1:
        header_end = raw_bytes.find(b"\n\n")
    header_bytes = raw_bytes if header_end == -1 else raw_bytes[:header_end]
    unfolded = re.sub(rb"\r?\n[ \t]+", b" ", header_bytes)
    match = re.search(rb"(?im)^message-id:\s*(.+?)\s*$", unfolded)
    if not match:
        return ""
    return match.group(1).decode("ascii", "replace").strip().strip("<>").lower()


def run_himalaya(arguments):
    himalaya = os.environ.get("MAIL_NTFY_HIMALAYA", "himalaya")
    return subprocess.run(
        [himalaya, *arguments],
        capture_output=True,
        text=True,
    )


def candidate_score(envelope, subject, sender):
    env_subject = normalize_text(text_of(envelope.get("subject")))
    env_from = normalize_text(text_of(envelope.get("from")))
    want_subject = normalize_text(subject)
    want_sender = normalize_text(sender)
    score = 0
    if want_subject and env_subject:
        if env_subject == want_subject:
            score += 10
        elif want_subject in env_subject or env_subject in want_subject:
            score += 5
    if want_sender and env_from:
        if want_sender in env_from or env_from in want_sender:
            score += 3
    return score


def find_message(account, message_id, subject, sender):
    listed = run_himalaya(
        ["envelope", "list", "--account", account, "--json", "--page-size", "100"]
    )
    if listed.returncode != 0:
        print(listed.stderr.strip(), file=sys.stderr, flush=True)
        return None
    try:
        payload = json.loads(listed.stdout)
    except json.JSONDecodeError:
        print("himalaya 返回了无效 JSON", file=sys.stderr, flush=True)
        return None
    envelopes = find_envelopes(payload)
    scored = [
        (candidate_score(envelope, subject, sender), index, envelope)
        for index, envelope in enumerate(envelopes)
    ]
    if subject or sender:
        scored = [item for item in scored if item[0] > 0]
    scored.sort(key=lambda item: (item[0], -item[1]), reverse=True)
    target = message_id.strip().strip("<>").lower()
    for _, _, envelope in scored[:15]:
        envelope_id = str(envelope.get("id"))
        raw = run_himalaya(
            [
                "message",
                "read",
                "--account",
                account,
                "--mailbox",
                "inbox",
                "--raw",
                envelope_id,
            ]
        )
        if raw.returncode != 0:
            continue
        if not target:
            return envelope_id
        if parse_message_id(raw.stdout.encode("utf-8", "replace")) == target:
            return envelope_id
    return None


def open_mail(args):
    account = args.account
    if account and account not in ACCOUNTS:
        raise SystemExit(f"unknown account: {account}")
    accounts = [account] if account else ["gmail", "foxmail", "netease", "outlook"]
    message_id = args.mid
    if not message_id and args.mid_b64:
        message_id = b64url_decode(args.mid_b64)

    for attempt in range(4):
        print("正在查找邮件…" if attempt == 0 else "邮件尚未同步，重试…", flush=True)
        for current in accounts:
            envelope_id = find_message(current, message_id, args.subject or "", args.sender or "")
            if envelope_id:
                himalaya = os.environ.get("MAIL_NTFY_HIMALAYA", "himalaya")
                os.execvp(
                    himalaya,
                    [
                        himalaya,
                        "message",
                        "read",
                        "--account",
                        current,
                        "--mailbox",
                        "inbox",
                        envelope_id,
                    ],
                )
        if attempt < 3:
            time.sleep(2)

    tui = os.environ.get("MAIL_NTFY_HIMALAYA_TUI", "himalaya-tui")
    tui_args = [tui]
    if account:
        tui_args += ["--account", account]
    os.execvp(tui, tui_args)


def main():
    parser = argparse.ArgumentParser(prog="mail-ntfy")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("watch")
    sub.add_parser("history")
    open_parser = sub.add_parser("open")
    open_parser.add_argument("account")
    open_parser.add_argument("mid", nargs="?", default="")
    open_parser.add_argument("subject", nargs="?", default="")
    open_parser.add_argument("sender", nargs="?", default="")
    open_parser.add_argument("--mid-b64", default="")
    args = parser.parse_args()
    if args.command == "watch":
        watch(args)
    elif args.command == "history":
        history(args)
    elif args.command == "open":
        open_mail(args)


if __name__ == "__main__":
    main()
