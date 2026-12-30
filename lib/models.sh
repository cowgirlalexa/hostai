#!/usr/bin/env bash
# Model management and optional boot preload, shared by Ubuntu and Proxmox.
models_menu() {
  local answer tag available
  command -v ollama >/dev/null || { warn 'Install Ollama first.'; return 1; }
  printf '\n1) List installed models\n2) Pull a model\n3) Preload a model now (persistent)\n4) Enable persistent preload at boot\n5) Disable boot preload\n6) Show preload status\n0) Back\n'
  read -r -p 'Select: ' answer || return 0
  case "$answer" in
    1) ollama list ;;
    2)
      read -r -p 'Ollama model name/tag: ' tag || return 0
      valid_tag "$tag" || { warn 'Invalid model tag.'; return 1; }
      available="$(df -Pk /usr/share/ollama/.ollama/models 2>/dev/null | awk 'NR==2 {print $4}')" || true
      if [[ "$available" =~ ^[0-9]+$ && "$available" -lt 31457280 ]]; then
        warn 'Fewer than 30 GiB available in default model storage. Check configured OLLAMA_MODELS before pulling large models.'
      fi
      ask "Download model $tag from Ollama registry?" || return 0
      ollama pull "$tag" ;;
    3|4)
      read -r -p 'Locally installed model tag: ' tag || return 0
      valid_tag "$tag" || { warn 'Invalid model tag.'; return 1; }
      if ! curl -fsS "$(local_api)/api/tags" | jq -e --arg tag "$tag" '.models[]? | select(.name==$tag or .model==$tag)' >/dev/null; then
        warn "Model not installed locally: $tag"; return 1
      fi
      if [[ "$answer" == 3 ]]; then
        preload_now "$tag"
      else
        install_preload "$tag"
      fi ;;
    5)
      systemctl disable --now hostai-preload.service 2>/dev/null || true
      rm -f "$HOSTAI_PRELOAD_UNIT" "$HOSTAI_PRELOAD_SCRIPT" "$HOSTAI_CONFIG"
      systemctl daemon-reload
      msg 'Boot preload disabled. Loaded model is not forcibly unloaded.' ;;
    6)
      systemctl is-enabled hostai-preload.service 2>/dev/null || true
      systemctl status hostai-preload.service --no-pager 2>/dev/null || true
      ollama ps ;;
    0) return 0 ;;
    *) warn 'Invalid selection.' ;;
  esac
}
preload_now() {
  local model="$1" response
  require_command jq && require_command curl || return 1
  response="$(jq -nc --arg model "$model" '{model:$model,keep_alive:-1}')"
  curl -fsS --max-time 90 -H 'Content-Type: application/json' -d "$response" "$(local_api)/api/generate" >/dev/null
  msg "Requested preload: $model. Verify with ollama ps."
}
install_preload() {
  local tag="$1"
  mkdir -p "$HOSTAI_ETC" /usr/local/libexec
  printf 'MODEL=%s\n' "$tag" > "$HOSTAI_CONFIG"
  chmod 600 "$HOSTAI_CONFIG"
  cat >"$HOSTAI_PRELOAD_SCRIPT" <<'SCRIPT'
#!/usr/bin/env bash
set -Eeuo pipefail
. /etc/hostai/config
[[ "$MODEL" =~ ^[A-Za-z0-9][A-Za-z0-9_.:/-]*$ ]] || exit 1
for i in $(seq 1 30); do
  curl -fsS --max-time 2 http://127.0.0.1:11434/api/version >/dev/null 2>&1 && break
  sleep 2
done
curl -fsS --max-time 90 -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg model "$MODEL" '{model:$model,keep_alive:-1}')" \
  http://127.0.0.1:11434/api/generate >/dev/null
SCRIPT
  chmod 755 "$HOSTAI_PRELOAD_SCRIPT"
  write_managed "$HOSTAI_PRELOAD_UNIT" "[Unit]
Description=HostAI preload selected Ollama model
Wants=network-online.target
After=ollama.service network-online.target
Requires=ollama.service
[Service]
Type=oneshot
ExecStart=$HOSTAI_PRELOAD_SCRIPT
TimeoutStartSec=180
[Install]
WantedBy=multi-user.target"
  systemctl daemon-reload
  systemctl enable hostai-preload.service
  if ask 'Preload the selected model immediately?'; then systemctl start hostai-preload.service; fi
  msg 'Boot preload enabled; this is particularly useful for Home Assistant voice assistants.'
}
