# OpenCode Zen 免费层模型清单，opencode.nix 和 jcode.nix 共用。
#
# context / output 是网关声明的上下文窗口和最大输出 token 数；input 列出
# 模型接受的模态。清单与网关 /v1/models 实际暴露的可路由免费模型保持一致。
[
  {
    id = "big-pickle";
    name = "Big Pickle";
    context = 200000;
    output = 32000;
    input = [ "text" ];
  }
  {
    id = "deepseek-v4.1-flash-free";
    name = "DeepSeek V4.1 Flash Free";
    context = 200000;
    output = 32000;
    input = [ "text" "image" ];
    reasoning = true;
    thinkingLevels = [ "low" "medium" "high" ];
  }
  {
    id = "flint-v1.1-free";
    name = "Flint V1.1 Free";
    context = 262144;
    output = 262144;
    input = [ "text" ];
  }
  {
    id = "hy4-flash-free";
    name = "HY4 Flash Free";
    context = 1048576;
    output = 65536;
    input = [ "text" "image" ];
  }
  {
    id = "iceman-free";
    name = "Iceman Free";
    context = 262144;
    output = 131072;
    input = [ "text" ];
  }
  {
    id = "mimo-v2.6-flash-free";
    name = "MiMo V2.6 Flash Free";
    context = 200000;
    output = 32000;
    input = [ "text" "image" ];
  }
  {
    id = "muse-ember-1.1-free";
    name = "Muse Ember 1.1 Free";
    context = 1048576;
    output = 270000;
    input = [ "text" "image" ];
  }
  {
    id = "nemotron-3.5-lightning-free";
    name = "Nemotron 3.5 Lightning Free";
    context = 262144;
    output = 262144;
    input = [ "text" ];
  }
  {
    id = "nemotron-3.5-super-vl-free";
    name = "Nemotron 3.5 Super VL Free";
    context = 1048576;
    output = 131072;
    input = [ "text" "image" ];
  }
  {
    id = "subq-savant-1.4-free";
    name = "SubQ Savant 1.4 Free";
    context = 4194304;
    output = 4194304;
    input = [ "text" "image" ];
  }
]
