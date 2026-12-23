# CLIProxyAPI 用户级网关。上游 key 来自 rbw：nim_* / gemini_* / amd_* 每条一个账号，另有固定上游条目。
{ config, lib, pkgs, userSettings, ... }:
let
  rbw = lib.getExe pkgs.rbw;
  jq = lib.getExe pkgs.jq;
  stateDir = "${config.xdg.stateHome}/cliproxyapi";
  configPath = "${stateDir}/config.yaml";
  cf = import ./cf-models.nix { inherit lib; };
  sub2apiModels = import ./sub2api-models.nix;
  oauthModels = import ./oauth-models.nix;
  prefixes = import ./cliproxy-prefixes.nix;
  gatewayBase = "https://gateway.ai.cloudflare.com/v1/${userSettings.account_id}/${userSettings.gateway}";

  nimModels = [
    "bigcode/starcoder2-15b"
    "fastino/gliner2-pii"
    "google/gemma-3-12b-it"
    "google/gemma-3-4b-it"
    "minimaxai/minimax-m3.1-flash"
    "moonshotai/kimi-k3.1-pro"
    "nvidia/ai-synthetic-video-detector"
    "nvidia/cosmos-reason2-8b"
    "nvidia/embed-qa-4"
    "nvidia/ising-calibration-1.5-31b"
    "nvidia/llama-3.1-nemoguard-8b-topic-control"
    "nvidia/llama-3.1-nemotron-safety-guard-8b-v3"
    "nvidia/llama-3.2-nemoretriever-1b-vlm-embed-v1"
    "nvidia/llama-3.2-nv-embedqa-1b-v1"
    "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning"
    "nvidia/nemotron-3-ultra-550b-a55b"
    "nvidia/nemotron-3.5-bolt-e4b"
    "nvidia/nemotron-3.5-decision-8b"
    "nvidia/nemotron-3.5-embed-1b"
    "nvidia/nemotron-3.5-embed-8b"
    "nvidia/nemotron-3.5-lightning-30b-a3b"
    "nvidia/nemotron-3.5-super-vl-120b-a12b"
    "nvidia/nv-embedqa-mistral-7b-v2"
    "nvidia/nvclip"
    "nvidia/riva-translate-4b-instruct-v2"
    "perplexity-ai/pplx-decider-v1.3"
    "poolside/laguna-xs-2.1"
    "qwen/qwen4-35b-a3b"
    "snowflake/arctic-embed-l"
    "stepfun-ai/step-5-preview"
    "thinkingmachines/inkling-2-mini"
    "thinkingmachines/inkling-2-small"
    "z-ai/glm-5.3-flash"
  ];

  oc2Models = [
    "big-pickle"
    "deepseek-v4.1-flash-free"
    "flint-v1.1-free"
    "hy4-flash-free"
    "iceman-free"
    "mimo-v2.6-flash-free"
    "muse-ember-1.1-free"
    "nemotron-3.5-lightning-free"
    "nemotron-3.5-super-vl-free"
    "subq-savant-1.4-free"
  ];

  amdModels = [
    "deepseek-v4-flash-0731"
    "deepseek-v4.1-flash-1214"
    "gemma-4-31b"
    "glm-5.3-flash"
    "hy4-flash"
    "mimo-v2.6-flash"
    "minicpm5-2b"
    "minicpm-v-4.7-1b"
    "minicpm-v-4.7-35b-a3b"
    "qwen3.8-27b"
    "qwen3.8-flash"
  ];

  configGen = pkgs.writeShellScript "cliproxyapi-config" ''
    set -euo pipefail
    out="$1"
    state=${lib.escapeShellArg stateDir}
    secret_dir="$state/secrets"
    mkdir -p "$(dirname "$out")" "$state/auth" "$secret_dir"
    chmod 700 "$state" "$state/auth" "$secret_dir"

    for key in client-key management-key; do
      f="$secret_dir/$key"
      if [ ! -s "$f" ]; then
        (head -c 24 /dev/urandom | base64 | tr -d '\n') > "$f"
        chmod 600 "$f"
      fi
    done
    client_key="$(cat "$secret_dir/client-key")"
    mgmt_key="$(cat "$secret_dir/management-key")"

    nim_keys='[]'
    gemini_keys='[]'
    amd_keys='[]'
    rbw_list=""
    if ${rbw} unlocked >/dev/null 2>&1; then
      rbw_list="$(${rbw} list 2>/dev/null | sort -u)" || rbw_list=""
    fi
    if [ -z "$rbw_list" ]; then
      if [ -f "$out" ]; then
        echo "cliproxyapi-config: rbw locked; keeping existing config" >&2
        exit 0
      fi
      echo "cliproxyapi-config: rbw locked; writing config without upstream keys" >&2
    fi
    if [ -n "$rbw_list" ]; then
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        case "$name" in
          nim_*|gemini_*|amd_*)
            key="$(${rbw} get "$name" 2>/dev/null | tr -d '\r\n')"
            if [ -z "$key" ]; then
              echo "cliproxyapi-config: skip empty/missing rbw entry $name" >&2
              continue
            fi
            item="$(${jq} -nc --arg k "$key" '{"api-key": $k}')"
            case "$name" in
              nim_*)
                nim_keys="$(${jq} -c --argjson item "$item" '. + [$item]' <<<"$nim_keys")"
                ;;
              gemini_*)
                gemini_keys="$(${jq} -c --argjson item "$item" '. + [$item]' <<<"$gemini_keys")"
                ;;
              amd_*)
                amd_keys="$(${jq} -c --argjson item "$item" '. + [$item]' <<<"$amd_keys")"
                ;;
            esac
            ;;
        esac
      done <<< "$rbw_list"
    fi

    fnos_key=""
    sub2api_key=""
    cf_gateway_key=""
    worker_key=""
    oauth_key=""
    if [ -n "$rbw_list" ]; then
      fnos_key="$(${rbw} get fnos-gateway 2>/dev/null | tr -d '\r\n' || true)"
      sub2api_key="$(${rbw} get sub2api 2>/dev/null | tr -d '\r\n' || true)"
      cf_gateway_key="$(${rbw} get cloudflare-aig 2>/dev/null | tr -d '\r\n' || true)"
      worker_key="$(${rbw} get cf_gemini_worker 2>/dev/null | tr -d '\r\n' || true)"
      oauth_key="$(${rbw} get cf_gemini_oauth 2>/dev/null | tr -d '\r\n' || true)"
    fi
    fnos_keys="$(${jq} -nc --arg k "$fnos_key" 'if $k == "" then [] else [{"api-key": $k}] end')"
    sub2api_keys="$(${jq} -nc --arg k "$sub2api_key" 'if $k == "" then [] else [{"api-key": $k}] end')"
    cf_gateway_keys="$(${jq} -nc --arg k "$cf_gateway_key" 'if $k == "" then [] else [{"api-key": $k}] end')"
    oauth_keys="$(${jq} -nc --arg k "$oauth_key" 'if $k == "" then [] else [{"api-key": $k}] end')"

    old_server_id=""
    old_mgmt=""
    if [ -f "$out" ] && ${jq} -e . "$out" >/dev/null 2>&1; then
      old_server_id="$(${jq} -r '.server["server-id"] // ""' "$out")"
      old_mgmt="$(${jq} -r '.management["secret-key"] // ""' "$out")"
    fi
    case "$old_mgmt" in
      \$2*) mgmt_key="$old_mgmt" ;;
    esac

    tmp="$out.tmp.$$"
    ${jq} -n \
      --arg client "$client_key" \
      --arg mgmt "$mgmt_key" \
      --arg server_id "$old_server_id" \
      --arg authdir "$state/auth" \
      --arg gateway_base "${gatewayBase}" \
      --arg worker_key "$worker_key" \
      --argjson nim "$nim_keys" \
      --argjson gemini "$gemini_keys" \
      --argjson amd "$amd_keys" \
      --argjson fnos "$fnos_keys" \
      --argjson sub2api "$sub2api_keys" \
      --argjson cf_gateway "$cf_gateway_keys" \
      --argjson gemini_oauth "$oauth_keys" \
      --argjson nim_models '${builtins.toJSON nimModels}' \
      --argjson oc2_models '${builtins.toJSON oc2Models}' \
      --argjson amd_models '${builtins.toJSON amdModels}' \
      --argjson cf_models '${builtins.toJSON (map (m: m.id) cf.models)}' \
      --argjson sub2api_models '${builtins.toJSON (map (m: m.id) sub2apiModels)}' \
      --argjson oauth_models '${builtins.toJSON (map (m: m.id) oauthModels)}' \
      '
      {
        "config-version": 8,
        server: { host: "127.0.0.1", port: 8317 },
        management: { "secret-key": $mgmt },
        access: { "api-keys": [ $client ] },
        oauth: { "auth-dir": $authdir }
      }
      + {
        "api-keys": (
          (if (($gemini | length) + ($gemini_oauth | length)) > 0 then {
            gemini: (
              (if ($gemini | length) > 0 then [ {
                name: "gemini",
                "base-url": (if $worker_key != "" then "https://gemini.wha1e.dpdns.org" else "https://generativelanguage.googleapis.com" end),
                headers: (if $worker_key != "" then { "x-proxy-token": $worker_key } else {} end),
                keys: $gemini
              } ] else [] end)
              + (if ($gemini_oauth | length) > 0 then [ {
                name: "gemini-oauth",
                prefix: "${prefixes.oauth}",
                "base-url": "https://gemini-oauth.wha1e.dpdns.org",
                keys: $gemini_oauth,
                models: ($oauth_models | map({ name: . }))
              } ] else [] end)
            )
          } else {} end)
          + {
            "openai-compatibility": (
              (if ($nim | length) > 0 then [ {
                name: "nvidia-nim",
                prefix: "${prefixes.nim}",
                "base-url": "https://integrate.api.nvidia.com/v1",
                keys: $nim,
                models: ($nim_models | map({ name: . }))
              } ] else [] end)
              + (if ($amd | length) > 0 then [ {
                name: "amd-token-factory",
                prefix: "${prefixes.amd}",
                "base-url": "https://developer.amd.com.cn/radeon/api/v1",
                keys: $amd,
                models: ($amd_models | map({ name: . }))
              } ] else [] end)
              + (if ($fnos | length) > 0 then [ {
                name: "zen-fnos",
                prefix: "${prefixes.fnos}",
                "base-url": "http://10.144.0.1:10086/v1",
                "proxy-url": "direct",
                keys: $fnos,
                models: ($oc2_models | map({ name: . }))
              } ] else [] end)
              + (if ($sub2api | length) > 0 then [ {
                name: "sub2api",
                prefix: "${prefixes.sub2api}",
                "base-url": "https://sub2api.tail09f287.ts.net/v1",
                keys: $sub2api,
                models: ($sub2api_models | map({ name: . }))
              } ] else [] end)
              + (if ($cf_gateway | length) > 0 then [
                {
                  name: "cf-gateway",
                  prefix: "${prefixes.cf}",
                  "base-url": ($gateway_base + "/compat"),
                  keys: $cf_gateway,
                  models: ($cf_models | map({ name: . }))
                },
                {
                  name: "cf-openrouter",
                  prefix: "${prefixes.openrouter}",
                  "base-url": ($gateway_base + "/openrouter"),
                  keys: $cf_gateway,
                  models: [ { name: "openrouter/free", alias: "free" } ]
                }
              ] else [] end)
              + [ {
                name: "opencode2api",
                prefix: "${prefixes.zen}",
                "base-url": "http://127.0.0.1:8080/v1",
                keys: [ { "api-key": "local-key", "proxy-url": "direct" } ],
                models: ($oc2_models | map({ name: . }))
              } ]
            )
          }
        )
      }
      | (if $server_id == "" then . else .server["server-id"] = $server_id end)
      ' > "$tmp"
    chmod 600 "$tmp"
    if [ -f "$out" ] && [ "$(${jq} -S . "$out" 2>/dev/null || true)" = "$(${jq} -S . "$tmp")" ]; then
      rm -f "$tmp"
    else
      mv "$tmp" "$out"
    fi
  '';
in
{
  home.packages = [ pkgs.cliproxyapi ];

  systemd.user.services.cliproxyapi = {
    Unit = {
      Description = "CLIProxyAPI user gateway";
      After = [ "network-online.target" "opencode2api.service" ];
      Wants = [ "network-online.target" "opencode2api.service" ];
    };
    Service = {
      Type = "simple";
      ExecStartPre = "${configGen} ${configPath}";
      ExecStart = "${lib.getExe pkgs.cliproxyapi} -config ${configPath}";
      Restart = "on-failure";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # 开机/重启时 rbw 往往还没解锁，首轮配置只有本机 zen 分组。
  # 定时重新生成：rbw 解锁后自动补齐上游分组，CLIProxyAPI 会热加载配置。
  systemd.user.services.cliproxyapi-config-refresh = {
    Service = {
      Type = "oneshot";
      ExecStart = "${configGen} ${configPath}";
    };
  };

  systemd.user.timers.cliproxyapi-config-refresh = {
    Timer = {
      OnBootSec = "1min";
      OnUnitActiveSec = "2min";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
