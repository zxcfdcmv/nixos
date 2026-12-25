#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
import tempfile


def command(env_name, fallback):
    return os.environ.get(env_name, fallback)


def sanitize(value):
    return re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", "", str(value or ""))


def line_text(value):
    return re.sub(r"\s+", " ", sanitize(value)).strip()


def find_notification(notification_id):
    makoctl = command("MAKO_DETAIL_MAKOCTL", "makoctl")
    for subcommand in ("list", "history"):
        try:
            result = subprocess.run(
                [makoctl, subcommand, "-j"],
                capture_output=True,
                text=True,
            )
        except OSError:
            continue
        if result.returncode != 0:
            continue
        try:
            notifications = json.loads(result.stdout)
        except json.JSONDecodeError:
            continue
        for item in notifications:
            if isinstance(item, dict) and str(item.get("id")) == notification_id:
                return item
    return None


def markdown_for(payload):
    app = line_text(payload.get("app_name")) or "未知应用"
    summary = line_text(payload.get("summary")) or "(无标题)"
    urgency = line_text(payload.get("urgency"))
    body = sanitize(payload.get("body")).strip()
    lines = [f"# {summary}", "", f"- 应用: {app}"]
    if urgency:
        lines.append(f"- 紧急度: {urgency}")
    lines.extend(["", "---", "", body or "(无正文)"])
    return "\n".join(lines) + "\n"


def write_markdown(payload):
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir()
    fd, path = tempfile.mkstemp(prefix="mako-detail-", suffix=".md", dir=runtime_dir)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(markdown_for(payload))
    return path


def edit_markdown(path):
    hx = command("MAKO_DETAIL_HX", "hx")
    try:
        subprocess.run([hx, path], check=False)
    except OSError as error:
        print(f"hx failed: {error}", file=sys.stderr, flush=True)
        try:
            with open(path, encoding="utf-8") as handle:
                sys.stdout.write(handle.read())
            sys.stdout.flush()
            input("按回车关闭...")
        except (OSError, EOFError):
            pass
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--edit":
        edit_markdown(sys.argv[2])
        return
    if len(sys.argv) != 2:
        return
    record = find_notification(sys.argv[1])
    if not record:
        return
    path = write_markdown(record)
    footclient = command("MAKO_DETAIL_FOOTCLIENT", "footclient")
    python = command("MAKO_DETAIL_PYTHON", sys.executable)
    try:
        result = subprocess.run(
            [
                footclient,
                "-N",
                "-E",
                "-a",
                "mako-detail",
                "-T",
                "通知详情",
                "-e",
                python,
                os.path.abspath(__file__),
                "--edit",
                path,
            ],
            check=False,
        )
        if result.returncode != 0:
            os.unlink(path)
    except OSError as error:
        print(f"footclient failed: {error}", file=sys.stderr, flush=True)
        try:
            os.unlink(path)
        except OSError:
            pass


if __name__ == "__main__":
    main()
