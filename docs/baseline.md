# 基线（2026-12-16）

## 启动

- 总耗时 26.07s
- firmware 4.915s
- loader 5.475s
- kernel 0.685s
- initrd 2.171s
- userspace 12.821s
- 慢服务：NetworkManager-wait-online 5.439s，systemd-modules-load 5.326s

## 文件系统与存储

- `/nix/store` 48G
- 根分区 473G，已用 391G（84%），可用 80G
- btrfs 子卷：`/`、`/home`、`/nix`
- system generation 6 个

## 内存

- 总计 14Gi，可用 13Gi，已用 1.6Gi
- zram 7.5G，算法 lz4，未使用
- swap 无磁盘分区

## Nix

- 版本 2.35.6
- `auto-optimise-store = true`
- `max-jobs = auto`，`cores = 0`
- 系统闭包约 23GiB（README 记录）

## 镜像与代理

- 二进制缓存：USTC 0.24s，NJU 0.47s，BFSU 0.60s，TUNA 1.03s，cache.nixos.org 1.20s
- GitHub 直连不可用
- `gh.wha1e.dpdns.org` 支持 git 与完整 URL
- `gh-proxy.org` 支持 git 与完整 URL
- lantian 旧缓存已迁移，新地址 `https://cache.lantian.pub/lantian`
