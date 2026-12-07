# rpi（bigfish1913/pi-rust）声明式安装与模型配置。
#
# 上游只发预编译二进制、没有 flake：musl 静态包 + fetchurl，构建阶段只是拷贝，
# 不触发 Rust 编译。GitHub release 直连超时，下载必须走代理。
{ config, pkgs, lib, userSettings, ... }:

let
  version = "1.0.0";

  # 升级：改 version，再让 nix 报出新的哈希填回 hash。
  rpi = pkgs.stdenvNoCC.mkDerivation {
    pname = "rpi";
    inherit version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/github.com/bigfish1913/pi-rust/releases/download/v${version}/rpi-v${version}-x86_64-unknown-linux-musl.tar.gz";
      hash = "sha256-wc2amHwdckGn5F9z7GN3V9jUCMObBg9Ly3R5Md5kuD0=";
    };

    # tarball 里 rpi 直接放在顶层，没有版本目录。
    sourceRoot = ".";

    dontConfigure = true;
    dontBuild = true;
    # 已经是 strip 过的静态二进制，再跑一遍只会变慢。
    dontStrip = true;

    installPhase = ''
      runHook preInstall
      install -Dm755 rpi $out/bin/rpi
      install -Dm644 LICENSE $out/share/doc/rpi/LICENSE
      runHook postInstall
    '';

    meta = {
      description = "Rust terminal coding agent";
      homepage = "https://github.com/bigfish1913/pi-rust";
      license = lib.licenses.mit;
      mainProgram = "rpi";
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    };
  };

  cf = import ./cf-models.nix { inherit lib; };
  sub2apiModels = import ./sub2api-models.nix;
  gatewayBase = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}";

  # 这些中转/网关后面的模型按 max_tokens 收输出上限，不认 max_completion_tokens。
  compat = { maxTokensField = "max_tokens"; };

  # rpi 只认 text / image；audio、video、pdf 声明了也没用。
  rpiInput = input: builtins.filter (x: x == "text" || x == "image") input;

  models = {
    # sub2api 必须排在第一位：v1 的 defaultProvider 只认已配置的 models.json key，
    # 没传 --model 时按 providers 声明顺序取第一个可用模型。
    sub2api = {
      name = "sub2api";
      api = "openai-completions";
      baseUrl = "https://sub2api.tail09f287.ts.net/v1";
      apiKey = "!${lib.getExe pkgs.rbw} get sub2api";
      models = map (model: {
        inherit (model) id name;
        contextWindow = model.context;
        maxTokens = model.output;
        input = rpiInput model.input;
        inherit compat;
      }) sub2apiModels;
    };

    cf_gateway = {
      name = "Cloudflare AI Gateway";
      api = "openai-completions";
      baseUrl = "${gatewayBase}/compat";
      apiKey = "!${lib.getExe pkgs.rbw} get cloudflare-aig";
      models = map (model: {
        inherit (model) id name;
        contextWindow = model.context;
        maxTokens = 32768;
        input = if model.vision then [ "text" "image" ] else [ "text" ];
        inherit compat;
      }) cf.models;
    };

    openrouter = {
      name = "OpenRouter (Cloudflare AI Gateway)";
      api = "openai-completions";
      baseUrl = "${gatewayBase}/openrouter";
      apiKey = "!${lib.getExe pkgs.rbw} get cloudflare-aig";
      models = [
        {
          id = "openrouter/free";
          name = "OpenRouter Free Router";
          contextWindow = 131072;
          maxTokens = 32768;
          input = [ "text" ];
          compat = compat;
        }
      ];
    };
  };

  # Nix 的 attrset 会按键名排序，但 rpi 依赖 providers 的声明顺序挑默认模型，
  # 所以这里按列表手工拼 JSON，保证 sub2api 在第一。
  providerOrder = [
    "sub2api"
    "cf_gateway"
    "openrouter"
  ];
  modelsJson =
    "{\"providers\":{"
    + lib.concatMapStringsSep "," (name: "\"${name}\":" + builtins.toJSON models.${name}) providerOrder
    + "}}";
in
{
  home.packages = [ rpi ];

  # settings.json 由 rpi 自己维护（rpi install 也会写），不纳入 Nix 管理。
  home.file.".rpi/agent/models.json".text = modelsJson;

  # 和 opencode 共用同一份全局指令，避免两边规则漂移。
  home.file.".rpi/agent/AGENTS.md".text = config.xdg.configFile."opencode/AGENTS.md".text;
}
