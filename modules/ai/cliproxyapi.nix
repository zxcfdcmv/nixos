# CLIProxyAPI 用户级网关。上游 key 来自 rbw：nim_* / gemini_* / amd_* 每条一个账号。
{ config, lib, pkgs, ... }:
let
  rbw = lib.getExe pkgs.rbw;
  jq = lib.getExe pkgs.jq;
  stateDir = "${config.xdg.stateHome}/cliproxyapi";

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
    if rbw_list="$(${rbw} list 2>/dev/null | sort -u)"; then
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
    else
      echo "cliproxyapi-config: rbw unavailable or locked; no upstream keys loaded" >&2
    fi

    ${jq} -n \
      --arg client "$client_key" \
      --arg mgmt "$mgmt_key" \
      --arg authdir "$state/auth" \
      --argjson nim "$nim_keys" \
      --argjson gemini "$gemini_keys" \
      --argjson amd "$amd_keys" \
      --argjson nim_models '${builtins.toJSON nimModels}' \
      --argjson oc2_models '${builtins.toJSON oc2Models}' \
      --argjson amd_models '${builtins.toJSON amdModels}' \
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
          (if ($gemini | length) > 0 then {
            gemini: [ {
              name: "gemini",
              "base-url": "https://generativelanguage.googleapis.com",
              keys: $gemini
            } ]
          } else {} end)
          + {
            "openai-compatibility": (
              (if ($nim | length) > 0 then [ {
                name: "nvidia-nim",
                "base-url": "https://integrate.api.nvidia.com/v1",
                keys: $nim,
                models: ($nim_models | map({ name: . }))
              } ] else [] end)
              + (if ($amd | length) > 0 then [ {
                name: "amd-token-factory",
                "base-url": "https://developer.amd.com.cn/radeon/api/v1",
                keys: $amd,
                models: ($amd_models | map({ name: . }))
              } ] else [] end)
              + [ {
                name: "opencode2api",
                "base-url": "http://127.0.0.1:8080/v1",
                keys: [ { "api-key": "local-key", "proxy-url": "direct" } ],
                models: ($oc2_models | map({ name: . }))
              } ]
            )
          }
        )
      }
      ' > "$out"
    chmod 600 "$out"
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
      ExecStartPre = "${configGen} %t/cliproxyapi/config.yaml";
      ExecStart = "${lib.getExe pkgs.cliproxyapi} -config %t/cliproxyapi/config.yaml";
      RuntimeDirectory = "cliproxyapi";
      Restart = "on-failure";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
