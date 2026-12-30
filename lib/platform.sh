#!/usr/bin/env bash
detect_platform() {
  PLATFORM=unknown
  local id='' ver='' os=''; [[ -r /etc/os-release ]] && os="$(cat /etc/os-release)"
  id="$(. /etc/os-release 2>/dev/null; printf '%s' "$ID")" || true
  ver="$(. /etc/os-release 2>/dev/null; printf '%s' "$VERSION_ID")" || true
  if command -v pveversion >/dev/null 2>&1 && [[ -r /etc/pve/.version ]]; then
    PLATFORM=proxmox
  elif [[ "$id" == ubuntu ]]; then
    PLATFORM=ubuntu
  fi
  [[ "$PLATFORM" != unknown ]] || die 'Supported systems: Ubuntu Linux and Proxmox VE. No changes made.'
  [[ -d /run/systemd/system ]] || warn 'Systemd is not running. Service actions may fail.'
  CPU_MODEL="$(awk -F: '/^model name[[:space:]]*:/ {sub(/^[[:space:]]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || true)"
  [[ -n "$CPU_MODEL" ]] || CPU_MODEL="$(LC_ALL=C lscpu 2>/dev/null | awk -F: '/^Model name:/ {sub(/^[[:space:]]+/, "", $2); print $2; exit}')"
  OS_ID="$id"; OS_VERSION="$ver"
}
inspect_host() {
  printf '\nPlatform: %s (%s %s)\nCPU: %s\n' "$PLATFORM" "$OS_ID" "$OS_VERSION" "$CPU_MODEL"
  command -v pveversion >/dev/null && pveversion || true
  uname -r
  free -h | head -2
  echo 'GPU PCI:'
  if command -v lspci >/dev/null; then lspci -nnk | grep -A 3 -Ei 'VGA compatible|Display controller|3D controller' || true
  else warn 'lspci missing; inspect without changing packages.'; fi
  echo 'Render nodes:'
  ls -l /dev/dri/renderD* 2>/dev/null || true
  echo 'Vulkan devices:'
  if command -v vulkaninfo >/dev/null; then
    vulkaninfo --summary 2>&1 | grep -E 'deviceName|driverName|driverInfo|ERROR' || true
  else echo '(vulkaninfo not installed)'; fi
  echo 'NVIDIA devices:'
  if command -v nvidia-smi >/dev/null; then nvidia-smi -L || true; else echo '(no nvidia-smi)'; fi
  echo 'Ollama:'
  if command -v ollama >/dev/null; then ollama --version || true; ollama ps || true
  else echo '(not installed)'; fi
  echo 'CPU power policies (read only):'
  local p; for p in /sys/devices/system/cpu/cpufreq/policy*; do
    [[ -d "$p" ]] || continue
    printf '%s %s / %s\n' "$(basename "$p")" "$(cat "$p/scaling_governor" 2>/dev/null || echo '?')" "$(cat "$p/energy_performance_preference" 2>/dev/null || echo 'n/a')"
  done
}
