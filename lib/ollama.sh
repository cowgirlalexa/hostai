#!/usr/bin/env bash
install_ollama() {
  msg 'Ollama official Linux installation script is downloaded for inspection before execution.'
  if [[ "$PLATFORM" == proxmox ]]; then
    warn 'Host-native AI competes with VMs for CPU/RAM; prefer Ubuntu guest unless direct GPU access is needed.'
  fi
  ask 'Download official Ollama installer to a temporary file?' || return 0
  require_command curl || return 1
  local script; script="$(mktemp)"
  if ! curl --proto '=https' --tlsv1.2 -fsSL https://ollama.com/install.sh -o "$script"; then
    rm -f "$script"; return 1
  fi
  sha256sum "$script"
  printf 'Downloaded to %s (inspect with less before confirming).\n' "$script"
  if ask 'Execute downloaded official Ollama installer as root?'; then
    sh "$script"
  else msg 'Installation cancelled.'; fi
  rm -f "$script"
}
backend_line() {
  case "$1" in
    cpu) printf '%s\n' 'Environment="OLLAMA_VULKAN=0"' 'Environment="GGML_VK_VISIBLE_DEVICES=-1"' 'Environment="CUDA_VISIBLE_DEVICES=-1"' 'Environment="ROCR_VISIBLE_DEVICES=-1"' 'Environment="OLLAMA_LLM_LIBRARY=cpu"' ;;
    vulkan) printf '%s\n' 'Environment="OLLAMA_VULKAN=1"' 'Environment="OLLAMA_IGPU_ENABLE=1"' 'Environment="OLLAMA_LLM_LIBRARY=vulkan"' ;;
    auto) printf '%s\n' 'Environment="OLLAMA_VULKAN=0"' ;;
    *) return 1 ;;
  esac
}
configure_backend() {
  local b lines config
  command -v ollama >/dev/null || { warn 'Install Ollama first.'; return 1; }
  printf '\n1) CPU-only\n2) Vulkan (Intel/AMD; experimental, requires accessible render node)\n3) Ollama default auto-detection (e.g. NVIDIA/ROCm)\n0) Cancel\n'
  read -r -p 'Backend: ' b || return 0
  case "$b" in 1) b=cpu;; 2) b=vulkan;; 3) b=auto;; 0) return 0;; *) warn 'Invalid backend.'; return 1;; esac
  if [[ "$b" == vulkan ]]; then
    if [[ ! -e /dev/dri/renderD128 ]] && ! compgen -G '/dev/dri/renderD*' >/dev/null; then
      warn 'No accessible DRM render node. No changes made.'; return 1
    fi
    if ! command -v vulkaninfo >/dev/null; then
      warn 'vulkaninfo missing. APT simulation will run before driver package installation.'
      if ask 'Install diagnostic Vulkan tools and Mesa userspace drivers?'; then
        safe_apt_install vulkan-tools mesa-vulkan-drivers || return 1
      fi
    fi
    if command -v vulkaninfo >/dev/null; then
      vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName|ERROR' || true
    fi
    warn 'Vulkan enumeration is not proof of GPU model offload; verify using ollama ps and journal.'
  fi
  if [[ -f "$HOSTAI_DROPIN" ]]; then
    msg "Existing HostAI drop-in: $HOSTAI_DROPIN (will be replaced after confirmation)"
  fi
  config="$(printf '[Service]\n%s\nEnvironment="OLLAMA_KEEP_ALIVE=-1"\n' "$(backend_line "$b")")"
  printf '%s\n' "$config"
  ask 'Write HostAI-only Ollama backend drop-in and restart Ollama?' || return 0
  write_managed "$HOSTAI_DROPIN" "$config"
  mkdir -p "$HOSTAI_ETC"
  printf '%s\n' "$b" > "$HOSTAI_ETC/backend"
  if [[ "$b" == vulkan ]] && id ollama >/dev/null 2>&1; then
    for group in render video; do getent group "$group" >/dev/null && usermod -aG "$group" ollama; done
  fi
  systemctl daemon-reload
  systemctl restart ollama
  systemctl is-active ollama || return 1
  msg 'Backend configured. Load a model, inspect ollama ps and journalctl -u ollama.'
}
configure_storage() {
  local dir size newfile
  command -v ollama >/dev/null || { warn 'Install Ollama first.'; return 1; }
  read -r -p 'Existing absolute directory path for models: ' dir || return 0
  [[ "$dir" == /* && "$dir" != "/" && "$dir" != *[[:space:]]* ]] || { warn 'Use an absolute path without whitespace.'; return 1; }
  [[ -d "$dir" ]] || { warn 'Directory does not exist. Create and mount storage explicitly first.'; return 1; }
  [[ ! -L "$dir" ]] || { warn 'Symlinks are not supported for the model directory.'; return 1; }
  size="$(df -Pk "$dir" | awk 'NR==2 {print $4}')"
  [[ "$size" =~ ^[0-9]+$ && "$size" -ge 31457280 ]] || { warn 'Less than 30 GiB free; refusing a large-model storage configuration.'; return 1; }
  if [[ "$dir" == /mnt/* || "$dir" == /media/* ]]; then
    mountpoint -q "$dir" || { warn 'Path under /mnt or /media must be an existing mount point.'; return 1; }
  fi
  newfile="$(printf '[Unit]\nRequiresMountsFor=%s\n[Service]\nEnvironment="OLLAMA_MODELS=%s"\n' "$dir" "$dir")"
  printf '%s\n' "$newfile"
  ask 'Apply model directory, grant ollama user access, and restart service?' || return 0
  id ollama >/dev/null || { warn 'ollama user missing.'; return 1; }
  chown ollama:ollama "$dir"
  write_managed /etc/systemd/system/ollama.service.d/96-hostai-storage.conf "$newfile"
  systemctl daemon-reload
  systemctl restart ollama
}
service_menu() {
  local v a host override
  command -v ollama >/dev/null || { warn 'Install Ollama first.'; return 1; }
  printf '\n1) Enable/start\n2) Restart\n3) Show status\n4) Bind API to specific local IPv4 (trusted LAN only)\n5) Restore default localhost bind\n0) Back\n'
  read -r -p 'Select: ' v || return 0
  case "$v" in
    1) systemctl enable --now ollama ;;
    2) systemctl restart ollama ;;
    3) systemctl status ollama --no-pager || true; systemctl show ollama -p Environment --no-pager ;;
    4)
      read -r -p 'IPv4 address assigned to this host (no port): ' host || return 0
      [[ "$host" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { warn 'Invalid IPv4 syntax.'; return 1; }
      if ! ip -4 -o addr show | awk '{print $4}' | cut -d/ -f1 | grep -Fxq "$host"; then
        warn 'Address not assigned to this host.'; return 1
      fi
      warn 'Ollama HTTP API has no built-in authentication; ensure firewall restrictions.'
      ask "Listen on $host:11434 (network firewall unchanged)?" || return 0
      write_managed /etc/systemd/system/ollama.service.d/97-hostai-network.conf "$(printf '[Service]\nEnvironment="OLLAMA_HOST=%s:11434"' "$host")"
      systemctl daemon-reload; systemctl restart ollama ;;
    5) rm -f /etc/systemd/system/ollama.service.d/97-hostai-network.conf; systemctl daemon-reload; systemctl restart ollama ;;
    0) return 0 ;;
    *) warn 'Invalid selection.' ;;
  esac
}
remove_managed() {
  warn 'Removes only HostAI v2 drop-ins, preload unit/script and config. Leaves Ollama/model files untouched.'
  ask 'Remove HostAI-managed settings?' || return 0
  systemctl disable --now hostai-preload.service 2>/dev/null || true
  rm -f "$HOSTAI_DROPIN" /etc/systemd/system/ollama.service.d/96-hostai-storage.conf /etc/systemd/system/ollama.service.d/97-hostai-network.conf "$HOSTAI_PRELOAD_UNIT" "$HOSTAI_PRELOAD_SCRIPT"
  rm -f "$HOSTAI_CONFIG" "$HOSTAI_ETC/backend"
  rmdir "$HOSTAI_ETC" 2>/dev/null || true
  systemctl daemon-reload
  if systemctl is-active --quiet ollama; then systemctl restart ollama; fi
  msg 'Managed settings removed; Ollama itself was not uninstalled.'
}
