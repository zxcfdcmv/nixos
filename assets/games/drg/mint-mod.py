#!/usr/bin/env python3
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path, PurePosixPath


CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME", str(Path.home() / ".config"))) / "mint"
CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME", str(Path.home() / ".cache"))) / "mint"
DATA_DIR = Path(os.environ.get("XDG_DATA_HOME", str(Path.home() / ".local/share"))) / "mint"
MODS_ROOT = DATA_DIR / "native_mods" / "data" / "mint_loader" / "mods"
STATE_FILE = CONFIG_DIR / "dll-mods.json"
ZIP_CACHE = CACHE_DIR / "dll-mod-zips"
API_BASE = "https://g-2475.modapi.io/v1/games/2475"
MAX_ZIP_BYTES = 512 * 1024 * 1024
MAX_UNPACKED_BYTES = 512 * 1024 * 1024
MODIO_RE = re.compile(
    r"^https?://(?:www\.)?mod\.io/g/drg/m/([^/?#]+)(?:/[^/?#]*)?(?:#(\d+)(?:/(\d+))?)?/?(?:\?.*)?$"
)


class DownloadError(Exception):
    pass


def fail(message):
    print(f"错误：{message}", file=sys.stderr)
    sys.exit(1)


def mods_dir(create=True):
    path = MODS_ROOT
    if create:
        path.mkdir(parents=True, exist_ok=True)
    return path


def read_state():
    try:
        state = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        if not isinstance(state, dict) or not isinstance(state.get("mods"), dict):
            raise ValueError
        return state
    except (OSError, ValueError):
        return {"version": 1, "mods": {}}


def save_state(state):
    STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=f".{STATE_FILE.name}.", dir=STATE_FILE.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as sink:
            json.dump(state, sink, ensure_ascii=False, indent=2)
            sink.write("\n")
        os.replace(temp_name, STATE_FILE)
    except Exception:
        Path(temp_name).unlink(missing_ok=True)
        raise


def load_state():
    state = read_state()
    changed = False
    root = MODS_ROOT
    if root.exists():
        for item in root.iterdir():
            if not item.is_dir() or item.name.startswith("."):
                continue
            legacy = item / ".mint-mod.json"
            if not legacy.is_file():
                continue
            if item.name not in state["mods"]:
                try:
                    state["mods"][item.name] = json.loads(legacy.read_text(encoding="utf-8"))
                    changed = True
                except (OSError, ValueError):
                    pass
            legacy.unlink(missing_ok=True)
    if changed:
        save_state(state)
    return state


def parse_url(url):
    match = MODIO_RE.match(url.strip())
    if not match:
        return None
    slug, mod_id, file_id = match.groups()
    return slug.lower(), (int(mod_id) if mod_id else None), (int(file_id) if file_id else None)


def api_token():
    path = CONFIG_DIR / "config.json"
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
        token = config["provider_parameters"]["modio"]["oauth"]
    except (OSError, ValueError, KeyError, TypeError):
        token = None
    if not token:
        raise DownloadError("Mint 里还没有登录 mod.io（缺少 OAuth token）")
    return token


def api_get(path, token):
    url = f"{API_BASE}{path}"
    last_error = None
    for attempt in range(3):
        request = urllib.request.Request(
            url,
            headers={
                "Authorization": f"Bearer {token}",
                "Accept": "application/json",
                "User-Agent": "mint-mod/1.0",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as error:
            if error.code < 500:
                raise DownloadError(f"mod.io API 返回 HTTP {error.code}（{url}）") from None
            last_error = f"mod.io API 返回 HTTP {error.code}（{url}）"
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            last_error = f"连接 mod.io API 失败：{error}"
        if attempt < 2:
            time.sleep(1 + attempt)
    raise DownloadError(last_error)


def pick_mod(data, slug):
    if isinstance(data, dict) and "data" in data:
        rows = data["data"]
    elif isinstance(data, list):
        rows = data
    else:
        rows = [data]
    for row in rows:
        if isinstance(row, dict) and str(row.get("name_id", "")).lower() == slug:
            return row
    return rows[0] if rows and isinstance(rows[0], dict) else None


def pick_latest_file(mod):
    modfile = mod.get("modfile")
    if isinstance(modfile, dict) and modfile.get("id"):
        return int(modfile["id"])
    files = api_get(f"/mods/{mod['id']}/files", api_token())
    rows = files.get("data", files if isinstance(files, list) else [])
    if not rows:
        raise DownloadError("mod.io 没有返回这个模组的文件")
    rows = sorted(rows, key=lambda row: (row.get("date_added", 0), row.get("id", 0)), reverse=True)
    return int(rows[0]["id"])


def download_binary(url, destination, expected_md5):
    request = urllib.request.Request(
        url,
        headers={"Authorization": f"Bearer {api_token()}", "User-Agent": "mint-mod/1.0"},
    )
    destination.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=f".{destination.name}.", dir=destination.parent)
    temp_path = Path(temp_name)
    try:
        digest = hashlib.md5()
        total = 0
        with os.fdopen(fd, "wb") as sink, urllib.request.urlopen(request, timeout=120) as response:
            while True:
                chunk = response.read(1024 * 128)
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_ZIP_BYTES:
                    raise DownloadError("模组超过 512 MiB，已拒绝下载")
                digest.update(chunk)
                sink.write(chunk)
        if expected_md5 and digest.hexdigest().lower() != expected_md5.lower():
            raise DownloadError("下载文件的 MD5 与 mod.io 元数据不一致")
        os.replace(temp_path, destination)
    except urllib.error.HTTPError as error:
        temp_path.unlink(missing_ok=True)
        raise DownloadError(f"下载失败：HTTP {error.code}") from None
    except (urllib.error.URLError, TimeoutError, OSError) as error:
        temp_path.unlink(missing_ok=True)
        raise DownloadError(f"下载失败：{error}") from None
    except Exception:
        temp_path.unlink(missing_ok=True)
        raise


def lookup_mint_cache(parsed):
    path = CACHE_DIR / "cache.json"
    if not path.exists():
        return None
    try:
        cache = json.loads(path.read_text(encoding="utf-8"))["cache"]["modio"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    slug, anchor_mod_id, anchor_file_id = parsed
    mod_id = anchor_mod_id or cache.get("mod_id_map", {}).get(slug)
    if mod_id is None:
        for candidate, value in cache.get("mod_id_map", {}).items():
            if candidate.lower() == slug:
                mod_id = value
                break
    if mod_id is None:
        return None
    mod = cache.get("mods", {}).get(str(mod_id)) or {}
    file_id = anchor_file_id or mod.get("latest_modfile")
    if file_id is None:
        return None
    blob = cache.get("modfile_blobs", {}).get(str(file_id))
    if not blob:
        return None
    blob_path = CACHE_DIR / "blobs" / blob
    if not blob_path.exists():
        return None
    version = None
    for item in mod.get("modfiles", []):
        if item.get("id") == file_id:
            version = item.get("version")
            break
    return {
        "slug": mod.get("name_id") or slug,
        "name": mod.get("name") or slug,
        "mod_id": int(mod_id),
        "file_id": int(file_id),
        "version": version,
        "blob_path": blob_path,
    }


def lookup_local(parsed):
    slug, anchor_file_id = parsed[0], parsed[2]
    state = load_state()
    key = sanitize_slug(slug)
    meta = state["mods"].get(key)
    if meta is None:
        for candidate, value in state["mods"].items():
            if str(value.get("name_id", "")).lower() == slug:
                key, meta = candidate, value
                break
    if not isinstance(meta, dict):
        return None
    try:
        mod_id = int(meta["mod_id"])
        file_id = int(anchor_file_id or meta["file_id"])
    except (ValueError, KeyError, TypeError):
        return None
    zip_path = ZIP_CACHE / f"{mod_id}-{file_id}.zip"
    if not zip_path.exists():
        return None
    return {
        "slug": meta.get("name_id") or key,
        "name": meta.get("name") or key,
        "mod_id": mod_id,
        "file_id": file_id,
        "version": meta.get("version"),
        "blob_path": zip_path,
    }


def resolve_from_api(parsed):
    slug, anchor_mod_id, anchor_file_id = parsed
    token = api_token()
    if anchor_mod_id:
        mod = api_get(f"/mods/{anchor_mod_id}", token)
    else:
        mod = pick_mod(api_get(f"/mods?name_id={urllib.parse.quote(slug, safe='')}", token), slug)
    if not isinstance(mod, dict) or not mod.get("id"):
        raise DownloadError(f"mod.io 上找不到模组：{slug}")
    mod_id = int(mod["id"])
    file_id = anchor_file_id or pick_latest_file(mod)
    file_info = api_get(f"/mods/{mod_id}/files/{file_id}", token)
    download = file_info.get("download") or {}
    binary_url = download.get("binary_url")
    if not binary_url:
        raise DownloadError("mod.io 没有返回下载地址")
    if urllib.parse.urlparse(binary_url).hostname != "g-2475.modapi.io":
        raise DownloadError("mod.io 返回了非预期的下载域名")
    md5 = ((file_info.get("filehash") or {}).get("md5")) or None
    result = {
        "slug": mod.get("name_id") or slug,
        "name": mod.get("name") or slug,
        "mod_id": mod_id,
        "file_id": int(file_id),
        "version": file_info.get("version"),
        "blob_path": None,
    }
    zip_cache = ZIP_CACHE / f"{mod_id}-{file_id}.zip"
    if zip_cache.exists():
        try:
            if not md5 or hashlib.md5(zip_cache.read_bytes()).hexdigest().lower() == md5.lower():
                result["blob_path"] = zip_cache
                return result
        except OSError:
            pass
    cached = lookup_mint_cache((slug, mod_id, int(file_id)))
    if cached and cached["file_id"] == int(file_id):
        try:
            if not md5 or hashlib.md5(cached["blob_path"].read_bytes()).hexdigest().lower() == md5.lower():
                result["blob_path"] = cached["blob_path"]
                return result
        except OSError:
            pass
    for attempt in range(3):
        try:
            download_binary(binary_url, zip_cache, md5)
            break
        except DownloadError:
            if attempt == 2:
                raise
            time.sleep(1 + attempt)
    result["blob_path"] = zip_cache
    return result


def resolve_mod(parsed):
    try:
        return resolve_from_api(parsed), None
    except DownloadError as error:
        for lookup in (lookup_local, lookup_mint_cache):
            cached = lookup(parsed)
            if cached is not None:
                return cached, str(error)
        raise


def sanitize_slug(slug):
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", slug).strip(".-")
    if not cleaned:
        fail(f"无法从模组名生成目录：{slug!r}")
    return cleaned


def normalized_member(info):
    name = info.filename.replace("\\", "/")
    while name.startswith("./"):
        name = name[2:]
    return name


def extract_archive(blob_path, target):
    with zipfile.ZipFile(blob_path) as archive:
        entries = [(info, normalized_member(info)) for info in archive.infolist() if not info.is_dir()]
        lowered = [(info, name, name.lower()) for info, name in entries]
        candidates = []
        for _, name, low in lowered:
            if low == "dll/main.dll" or low.endswith("/dll/main.dll"):
                candidates.append(low[: -len("dll/main.dll")])
        if candidates:
            prefix = min(candidates, key=len)
            members = []
            for info, name, low in lowered:
                if not prefix or low.startswith(prefix):
                    relative = name[len(prefix):]
                    parts = relative.split("/")
                    if not parts:
                        continue
                    if parts[0].lower() == "dll":
                        parts[0] = "dll"
                        if len(parts) == 2 and parts[1].lower() == "main.dll":
                            parts[1] = "main.dll"
                        members.append((info, "/".join(parts)))
        else:
            top = [(info, name) for info, name, low in lowered if low == "main.dll"]
            if not top:
                fail("压缩包里没有 dll/main.dll 或 main.dll，这不是一个 UE4SS/MintCat DLL 模组；普通 PAK 模组请在 Mint 界面里添加")
            members = [(info, name) for info, name in entries]
        if not members:
            fail("压缩包中的 dll 目录为空")
        parent = target.parent
        parent.mkdir(parents=True, exist_ok=True)
        temp_dir = Path(tempfile.mkdtemp(prefix=f".{target.name}.tmp-", dir=parent))
        total = 0
        try:
            for info, relative in members:
                rel = PurePosixPath(relative)
                if rel.is_absolute() or ".." in rel.parts or not rel.parts:
                    continue
                total += info.file_size
                if total > MAX_UNPACKED_BYTES:
                    fail("模组解压后超过 512 MiB，已拒绝")
                destination = temp_dir.joinpath(*rel.parts)
                destination.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(info) as source, destination.open("wb") as sink:
                    shutil.copyfileobj(source, sink)
            if target.exists():
                shutil.rmtree(target)
            temp_dir.rename(target)
        except Exception:
            shutil.rmtree(temp_dir, ignore_errors=True)
            raise


def install(url):
    parsed = parse_url(url)
    if not parsed:
        fail(f"不是 mod.io 的 DRG 模组链接：{url}")
    try:
        resolved, fallback_reason = resolve_mod(parsed)
    except DownloadError as error:
        fail(f"下载或解析模组失败：{url}\n{error}")
    if fallback_reason:
        print(f"提示：在线检查失败，使用本地缓存（{fallback_reason}）", file=sys.stderr)
    slug = sanitize_slug(resolved["slug"])
    target = mods_dir() / slug
    meta = {
        "url": url,
        "name": resolved["name"],
        "name_id": resolved["slug"],
        "mod_id": resolved["mod_id"],
        "file_id": resolved["file_id"],
        "version": resolved["version"],
        "installed_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    extract_archive(resolved["blob_path"], target)
    state = load_state()
    state["mods"][slug] = meta
    save_state(state)
    print(f"已安装 {resolved['name']} ({resolved['version'] or '?'}) -> {target}")
    return slug


def has_dll(target):
    return target.is_dir() and any((target / rel).exists() for rel in ("dll/main.dll", "DLL/main.dll", "main.dll"))


def list_mods():
    state = load_state()
    if not state["mods"]:
        print("还没有安装任何 DLL 模组")
        return
    root = mods_dir(create=False)
    rows = []
    for slug, meta in sorted(state["mods"].items(), key=lambda kv: kv[0].lower()):
        meta = meta if isinstance(meta, dict) else {}
        label = meta.get("name", slug)
        version = meta.get("version") or "?"
        suffix = "" if has_dll(root / slug) else "\t(文件缺失)"
        rows.append(f"{slug}\t{label}\t{version}{suffix}")
    print("目录名\t模组\t版本")
    print("\n".join(rows))


def remove_mods(names):
    root = mods_dir(create=False)
    state = load_state()
    changed = False
    for name in names:
        if "/" in name or "\\" in name or name in (".", "..") or name.startswith("."):
            fail(f"非法模组目录名：{name}")
        target = root / name
        existed = target.is_dir()
        if existed:
            shutil.rmtree(target)
        recorded = name in state["mods"]
        if recorded:
            del state["mods"][name]
            changed = True
        if existed:
            print(f"已删除：{name}")
        elif recorded:
            print(f"已从状态移除：{name}")
        else:
            print(f"未找到：{name}", file=sys.stderr)
    if changed:
        save_state(state)


def usage():
    print(
        """用法：
  mint mod <mod.io DRG 模组链接>...   从链接下载并安装/更新 UE4SS/MintCat DLL 模组
  mint mod list                      列出已安装的 DLL 模组
  mint mod remove <目录名>...        删除 DLL 模组

例：
  mint mod https://mod.io/g/drg/m/run-and-gun
  mint mod https://mod.io/g/drg/m/omnisprint

链接只用于 UE4SS/MintCat 单 DLL 模组；普通 PAK 模组仍在 Mint 界面里添加。
安装/更新后直接启动游戏，不需要在 Mint 里点 Apply。
已安装记录保存在 ~/.config/mint/dll-mods.json。"""
    )


def main(argv):
    if not argv or argv[0] in ("-h", "--help", "help"):
        usage()
        return
    if argv[0] == "list":
        list_mods()
        return
    if argv[0] == "remove":
        if len(argv) < 2:
            fail("用法：mint mod remove <目录名>...")
        remove_mods(argv[1:])
        return
    for url in argv:
        install(url)


if __name__ == "__main__":
    main(sys.argv[1:])
