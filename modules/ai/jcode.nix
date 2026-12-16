# jcode（1jehuang/jcode）声明式安装与 provider 配置。
# 上游 flake.nix 只有 devShells、nixpkgs 无 jcode、grigio 停在 v0.93.0，
# 所以直接用官方 release 预编译二进制。
#
# 实测约定：config.toml 在 ~/.jcode/；key 走 api_key_env + env_file（相对
# ~/.config/jcode/），不支持 rpi 的 `!命令`。activation 无 tty、PATH 里也没有
# rbw-agent，预写 key 会拿到空值，所以用 wrapper 在每次启动时从 rbw 刷新。
# 名字 zen/openrouter 会撞内置 provider，改叫 zen_local/cf_openrouter；
# type="openrouter" 会破坏默认解析，CF 的 OpenRouter 入口也用 openai-compatible。
{ config, pkgs, lib, userSettings, ... }:

let
  version = "1.9.0";

  # jcode 不支持 `!command` 取 key，只能用 env_file。但 activation 无 tty/无
  # rbw 的 bin 在 PATH 时 `rbw get` 会失败（rbw 内部要 spawn rbw-agent），
  # 写空 key。改成每次启动 jcode 前刷新：此时用户在场、rbw agent 已解锁。
  # 取不到就保留旧文件，不写空值。
  jcodeEnvRefresh = pkgs.writeShellScript "jcode-refresh-env" ''
    set -u
    env_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/jcode"
    env_file="$env_dir/providers.env"
    get_k() { rbw get "$1" 2>/dev/null | tr -d '\n\r' || true; }
    fnos=$(get_k fnos-gateway)
    sub=$(get_k sub2api)
    cf=$(get_k cloudflare-aig)
    [ -n "$fnos$sub$cf" ] || exit 0
    mkdir -p "$env_dir"
    tmp=$(mktemp)
    {
      printf 'JCODE_ZEN_LOCAL_KEY=local-key\n'
      printf 'JCODE_ZEN_FNOS_KEY=%s\n' "$fnos"
      printf 'JCODE_SUB2API_KEY=%s\n' "$sub"
      printf 'JCODE_CF_GATEWAY_KEY=%s\n' "$cf"
      printf 'JCODE_CF_OPENROUTER_KEY=%s\n' "$cf"
    } > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$env_file"
  '';

  jcode = pkgs.stdenv.mkDerivation {
    pname = "jcode";
    inherit version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/1jehuang/jcode/releases/download/v${version}/jcode-linux-x86_64.tar.gz";
      hash = "sha256-KMjv/NP8KEfizP3XJ2twvt5obRrTdn+zk0w0tyjQD5s=";
    };

    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper ];

    installPhase = ''
      runHook preInstall
      install -Dm755 jcode-linux-x86_64.bin $out/bin/.jcode-unwrapped
      runHook postInstall
    '';

    postFixup = ''
      makeWrapper $out/bin/.jcode-unwrapped $out/bin/jcode \
        --prefix PATH : ${lib.makeBinPath [ pkgs.rbw pkgs.coreutils ]} \
        --run ${jcodeEnvRefresh}
    '';

    meta = {
      description = "High-performance coding agent harness";
      homepage = "https://github.com/1jehuang/jcode";
      license = lib.licenses.mit;
      mainProgram = "jcode";
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  cf = import ./cf-models.nix { inherit lib; };
  sub2apiModels = import ./sub2api-models.nix;
  gatewayBase = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}";

  # 网关 /v1/models 把这个 free 模型的上限报成 200k，active 时动态 catalog
  # 会覆盖下面的静态 context，所以 zen_local/zen_fnos 关掉 model_catalog，改用
  # 这份静态清单。非 active 的 provider 本来也只展示静态 models + default_model。
  zenModels = [
    { id = "big-pickle"; context = 200000; input = [ "text" ]; }
    { id = "deepseek-v4.1-flash-free"; context = 786432; input = [ "text" "image" ]; }
    { id = "flint-v1.1-free"; context = 262144; input = [ "text" ]; }
    { id = "hy4-flash-free"; context = 1048576; input = [ "text" "image" ]; }
    { id = "iceman-free"; context = 262144; input = [ "text" ]; }
    { id = "mimo-v2.6-flash-free"; context = 200000; input = [ "text" "image" ]; }
    { id = "muse-ember-1.1-free"; context = 1048576; input = [ "text" "image" ]; }
    { id = "nemotron-3.5-lightning-free"; context = 262144; input = [ "text" ]; }
    { id = "nemotron-3.5-super-vl-free"; context = 1048576; input = [ "text" "image" ]; }
    { id = "subq-savant-1.4-free"; context = 4194304; input = [ "text" "image" ]; }
  ];

  # rpi 的 maxTokens/effort 在 jcode 无对应字段，只迁移 id/context_window/input。
  mkModelBlock = provider: m: ''
    [[providers.${provider}.models]]
    id = "${m.id}"
    context_window = ${toString m.context}
    input = [ ${lib.concatMapStringsSep ", " (i: ''"${i}"'') (builtins.filter (i: i == "text" || i == "image") m.input)} ]'';

  cfToml = lib.concatMapStringsSep "\n" (m:
    mkModelBlock "cf_gateway" {
      inherit (m) id context;
      input = if m.vision then [ "text" "image" ] else [ "text" ];
    }) cf.models;

  sub2apiToml = lib.concatMapStringsSep "\n" (mkModelBlock "sub2api") sub2apiModels;

  zenToml = provider: lib.concatMapStringsSep "\n" (mkModelBlock provider) zenModels;


  providerConfig = ''
    [provider]
    default_provider = "zen_local"
    default_model = "deepseek-v4.1-flash-free"

    # 默认 countdown 会自动跨 provider 重发，遇 free 限额 429（网关拖 50s+）时
    # 还会转到同样用尽的 free 路由，必须手动切。
    cross_provider_failover = "manual"

    # TUI /model 的 provider allowlist（issue #460）；CLI `model list` 不过滤。
    model_picker_providers = [ "zen_local", "zen_fnos", "sub2api", "cf_gateway", "cf_openrouter" ]

    [display]
    show_thinking = false

    # 只有 cn.bing.com 稳定可达；默认 DuckDuckGo 会先超时约 15s 再回退 Bing。
    [websearch]
    engine = "bing"
    fallback_engines = []
    bing_market = "zh-CN"

    [providers.zen_fnos]
    type = "openai-compatible"
    base_url = "http://10.144.0.1:10086/v1"
    auth = "bearer"
    api_key_env = "JCODE_ZEN_FNOS_KEY"
    env_file = "providers.env"
    requires_api_key = true
    model_catalog = false
    default_model = "big-pickle"

    ${zenToml "zen_fnos"}

    [providers.zen_local]
    type = "openai-compatible"
    base_url = "http://127.0.0.1:8080/v1"
    auth = "bearer"
    api_key_env = "JCODE_ZEN_LOCAL_KEY"
    env_file = "providers.env"
    requires_api_key = true
    model_catalog = false
    default_model = "deepseek-v4.1-flash-free"

    ${zenToml "zen_local"}

    [providers.sub2api]
    type = "openai-compatible"
    base_url = "https://sub2api.tail09f287.ts.net/v1"
    auth = "bearer"
    api_key_env = "JCODE_SUB2API_KEY"
    env_file = "providers.env"
    requires_api_key = true
    default_model = "deepseek-v4.1-flash"

    ${sub2apiToml}

    [providers.cf_gateway]
    type = "openai-compatible"
    base_url = "${gatewayBase}/compat"
    auth = "bearer"
    api_key_env = "JCODE_CF_GATEWAY_KEY"
    env_file = "providers.env"
    requires_api_key = true
    default_model = "dynamic/free"

    ${cfToml}

    [providers.cf_openrouter]
    type = "openai-compatible"
    base_url = "${gatewayBase}/openrouter"
    auth = "bearer"
    api_key_env = "JCODE_CF_OPENROUTER_KEY"
    env_file = "providers.env"
    requires_api_key = true
    default_model = "openrouter/free"

    [[providers.cf_openrouter.models]]
    id = "openrouter/free"
    context_window = 131072
    input = [ "text" ]
  '';

  jcodeConfig = pkgs.writeText "jcode-config.toml" providerConfig;
in
{
  home.packages = [ jcode ];

  # 全局指令沿用 opencode 那份，避免多处规则漂移。
  home.file."AGENTS.md".text = config.xdg.configFile."opencode/AGENTS.md".text;

  # AGENTS.md 是三方共用的，不能为 jcode 删条目；偏置写进 jcode 独有文件。
  home.file.".jcode/preferred-tools.md".text = ''
    # jcode 工具偏置
    - 搜代码用自带 agentgrep（内嵌 ripgrep，grep/find/outline/trace 四种模式），
      不要依赖外部 rg/fd/ast-grep；它们不在 NixOS 的 jcode 运行路径里。
    - 网页检索用自带 websearch（已配 Bing），取正文用 webfetch。
    - 深度检索、需登录态/业务头的墙内站点，可用 bash 调外部 wsearch --deep、
      wfetch、agent-browser；这些是兜底，不是首选。
  '';

  # config.toml 可被 jcode 改写（/model 等会 save），不能链回只读 store；
  # 每次重生成 provider 段落，保留用户已切换的 default_provider/model。
  home.activation.jcodeConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    config_dir="$HOME/.jcode"
    config="$config_dir/config.toml"
    mkdir -p "$config_dir"

    cur_provider="$(${lib.getExe pkgs.gnugrep} -m1 '^default_provider' "$config" 2>/dev/null | sed -n 's/^[^=]*= *"\([^"]*\)".*/\1/p' || true)"
    cur_model="$(${lib.getExe pkgs.gnugrep} -m1 '^default_model' "$config" 2>/dev/null | sed -n 's/^[^=]*= *"\([^"]*\)".*/\1/p' || true)"

    cp ${jcodeConfig} "$config"

    # model_catalog=false 只停刷新，context_window 仍优先读已落盘的 /models
    # 缓存（旧值 200K 会盖掉静态 context_window），必须清掉。
    rm -f "$config_dir/cache/zen_local_models.json" "$config_dir/cache/zen_fnos_models.json"
    if [ -n "$cur_provider" ]; then
      sed -i "0,/^default_provider = .*/s/^default_provider = .*/default_provider = \"$cur_provider\"/" "$config"
    fi
    if [ -n "$cur_model" ]; then
      sed -i "0,/^default_model = .*/s/^default_model = .*/default_model = \"$cur_model\"/" "$config"
    fi
    chmod 644 "$config"
  '';

  # 自定义 [providers.*] 不计入 has_any_available()，不预置就会被当新用户
  # 每次弹 onboarding；预置 onboarding_start_choice_shown=true 跳过。
  home.activation.jcodeOnboarding = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    jcode_dir="$HOME/.jcode"
    hints="$jcode_dir/setup_hints.json"
    mkdir -p "$jcode_dir"
    if [ ! -f "$hints" ]; then
      printf '{"onboarding_start_choice_shown": true}\n' > "$hints"
    elif ! ${lib.getExe pkgs.gnugrep} -q 'onboarding_start_choice_shown" *: *true' "$hints"; then
      ${lib.getExe pkgs.jq} '.onboarding_start_choice_shown = true' "$hints" > "$hints.tmp" && mv "$hints.tmp" "$hints"
    fi
  '';

}

