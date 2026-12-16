#!/usr/bin/env bash
set -u

fail=0

probe() {
  local name="$1" url="$2" timeout="${3:-12}"
  local out
  if out=$(curl -L -sS -o /dev/null -m "$timeout" -w '%{http_code} %{time_total}s' "$url" 2>/dev/null); then
    printf '%-28s %s\n' "$name" "$out"
    case "$out" in
      2*|3*) ;;
      *) fail=1 ;;
    esac
  else
    printf '%-28s FAIL\n' "$name"
    fail=1
  fi
}

probe_head() {
  local name="$1" url="$2"
  local out
  if out=$(curl -IL -sS -o /dev/null -m 10 -w '%{http_code} %{time_total}s' "$url" 2>/dev/null); then
    printf '%-28s %s\n' "$name" "$out"
    case "$out" in
      2*|3*) ;;
      *) fail=1 ;;
    esac
  else
    printf '%-28s FAIL\n' "$name"
    fail=1
  fi
}

probe_git() {
  local name="$1" url="$2"
  if timeout 25 git ls-remote "$url" HEAD >/dev/null 2>&1; then
    printf '%-28s ok\n' "$name"
  else
    printf '%-28s FAIL\n' "$name"
    fail=1
  fi
}

echo "== Nix binary caches =="
probe USTC "https://mirrors.ustc.edu.cn/nix-channels/store/nix-cache-info"
probe NJU "https://mirror.nju.edu.cn/nix-channels/store/nix-cache-info"
probe BFSU "https://mirrors.bfsu.edu.cn/nix-channels/store/nix-cache-info"
probe TUNA "https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store/nix-cache-info"
probe cache.nixos.org "https://cache.nixos.org/nix-cache-info"
probe lantian "https://cache.lantian.pub/lantian/nix-cache-info"
probe helix "https://helix.cachix.org/nix-cache-info"

echo "== GitHub proxies =="
probe wha1e "https://gh.wha1e.dpdns.org/https://github.com/NixOS/nixpkgs/raw/master/flake.nix"
probe gh-proxy "https://gh-proxy.org/https://github.com/NixOS/nixpkgs/raw/master/flake.nix"
probe_git wha1e-git "https://gh.wha1e.dpdns.org/https://github.com/nix-community/home-manager/"
probe_git gh-proxy-git "https://gh-proxy.org/https://github.com/nix-community/home-manager/"

echo "== nixpkgs git mirror =="
probe_head NJU-git "https://mirrors.nju.edu.cn/git/nixpkgs.git/info/refs?service=git-upload-pack"
probe_head TUNA-git "https://mirrors.tuna.tsinghua.edu.cn/git/nixpkgs.git/info/refs?service=git-upload-pack"

exit "$fail"
