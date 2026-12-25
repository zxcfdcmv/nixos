# CLIProxyAPI 各上游分组的模型前缀。客户端模型 ID 是 "<前缀>/<上游模型名>"，
# 必须和 cliproxyapi.nix 里对应分组的 prefix 完全一致，否则请求路由不到上游。
{
  cf = "cf";
  openrouter = "cf-openrouter";
  sub2api = "sub2api";
  zen = "zen";
  fnos = "fnos";
  oauth = "oauth";
  nim = "nim";
  amd = "amd";
}
