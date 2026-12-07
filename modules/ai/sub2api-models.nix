# sub2api 中转站可用的模型清单，opencode.nix 和 rpi.nix 共用。
#
# context / output 是站点声明的上下文窗口和最大输出 token 数，
# input 列出该模型接受的模态（rpi 只认 text / image，其余会过滤）。
[
  {
    id = "deepseek-v4.1-flash";
    name = "DeepSeek V4.1 Flash";
    context = 1000000;
    output = 384000;
    input = [ "text" "image" ];
    effort = [ "low" "high" "max" ];
  }
  {
    id = "glm-5.3-flash";
    name = "GLM-5.3-Flash";
    context = 1000000;
    output = 131072;
    input = [ "text" "image" "video" "pdf" ];
    effort = [ "low" "high" "max" ];
  }
  {
    id = "glm-5.3";
    name = "GLM-5.3";
    context = 1000000;
    output = 131072;
    input = [ "text" ];
    effort = [ "low" "high" "max" ];
  }
  {
    id = "kimi-k3.1-pro";
    name = "Kimi K3.1 Pro";
    context = 1048576;
    output = 131072;
    input = [ "text" "image" "video" ];
    effort = [ "max" ];
  }
  {
    id = "kimi-k2.7-code";
    name = "Kimi K2.7 Code";
    context = 262144;
    output = 262144;
    input = [ "text" "image" "video" ];
  }
  {
    id = "minimax-m3.1-flash";
    name = "MiniMax-M3.1 Flash";
    context = 1000000;
    output = 131072;
    input = [ "text" "image" "video" ];
  }
  {
    id = "qwen4-max";
    name = "Qwen4 Max";
    context = 1000000;
    output = 131072;
    input = [ "text" "image" "video" ];
    effort = [ "low" "medium" "xhigh" ];
  }
  {
    id = "qwen3.8-flash";
    name = "Qwen3.8 Flash";
    context = 1000000;
    output = 131072;
    input = [ "text" "image" "video" ];
    effort = [ "low" "medium" "xhigh" ];
  }
  {
    id = "mimo-v2.6-pro";
    name = "MiMo-V2.6-Pro";
    context = 1048576;
    output = 131072;
    input = [ "text" "image" "audio" "video" ];
  }
  {
    id = "mimo-v2.6-flash";
    name = "MiMo-V2.6-Flash";
    context = 1048576;
    output = 131072;
    input = [ "text" "image" "audio" "video" ];
  }
]
