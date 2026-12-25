# 工具
- 搜内容用 rg（默认忽略规则按需加 -uu/--hidden）、找文件用 fd、处理 JSON/YAML 用 jq/yq、批量替换用 sd；ast-grep 结构搜索要写全名（sg 被 setgroups 占了）。
- 网页：agent-browser read <url> 取正文；需要点击、登录态、截图时用 open <url> + snapshot（Edge）。直连被墙的站点用 wfetch <url>。
- 搜索：opencode 有自带网页检索；需要兜底或其他 agent 用 bash 跑 wsearch <问题>（--deep 走 exa）和 wfetch <url>。plan 模式只有 read/bash/docs，联网靠 wsearch / wfetch / agent-browser。
- 文档：markitdown 读 docx/xlsx/pptx/pdf；pandoc 把 Markdown 转 docx/pptx（--reference-doc 套模板）；xlsx 用 uvx --with openpyxl python -c，docx 段落改动用 python-docx。
- 库文档：ctx7 library <名字>、ctx7 docs <id> "<主题>"、ctx7 search "<问题>"。

# 上下文与输出
- 先定位再读：已知位置用 read 的 offset/limit 或 sed -n 'a,bp' 分段读；不确定位置先 rg -n / agentgrep outline。小文件或需要整体上下文时直接读，不要为省 token 拆成多次调用。
- 列文件按目标过滤（rg --files 路径/后缀，或用 fd）；目录很大时先看前 50 行确认结构，再按需缩小，别把无关列表全读进来。
- 命令输出先筛关键信息（rg -n 'error|warn|fail'、jq 投影、--stat/-q，或 tail 看末尾错误）；不要无条件接 | head -n 30，避免截掉末尾报错导致重跑。大日志落临时文件再按行号/关键词查。
- 避免重复读取同一文件或输出；已经拿到的行号和内容直接引用。

# 系统边界
- 不跑 nixos-rebuild，改完给我命令；不改 flake.lock，用 nix flake lock。
- 缺工具用 nix-shell -p <包名> --run '<命令>'，不进交互 shell。
- 禁 pip/npm/nix-env/nix profile；只有 pip/npm 才有的包，报给我决定。
- 联网拉依赖 60 秒没明显进展就停，不要反复重试；预计很慢先问我。

# shell
- 非交互：不用 vim/less/man，不用交互式 git（git 加 --no-pager -m）。
- 需要 root 用 sudo -n，失败就停。

# 文档与注释
- 默认不写注释；只在行为违反直觉或删掉会让人改错时写一行原因。不复述代码、参数含义、改动过程或取舍。
- 文档是手册，只写操作、行为和限制；只改需求涉及的段落，不顺手重写。
- 交付前逐句核对：每句话对应代码行为或一条使用约束，对不上的删掉。
