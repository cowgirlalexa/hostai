#!/usr/bin/env bash
# HostAI v2.0 development preview: Ubuntu and Proxmox Ollama deployments.
set -Eeuo pipefail
IFS=$'\n\t'
HERE="$(cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"
source "$HERE/lib/platform.sh"
source "$HERE/lib/ollama.sh"
source "$HERE/lib/models.sh"
source "$HERE/lib/benchmark.sh"

VERSION=2.0.0-dev
need_root() { (( EUID == 0 )) || die 'Run as root (sudo bash install.sh).'; }
main_menu() {
  while true; do
    printf '\n=== HostAI %s | %s ===\n' "$VERSION" "$PLATFORM"
    cat <<'MENU'
1) Inspect host and available compute backends (no changes)
2) Install/update Ollama (explicit confirmation)
3) Configure CPU/Vulkan backend (no OS firmware changes)
4) Set model storage directory (existing mounted filesystem)
5) Manage model download / persistent boot preload
6) Ollama service and network settings
7) Install/update benchmark helper
8) Remove HostAI-managed settings (preserves Ollama/models)
0) Exit
MENU
    local answer
    read -r -p 'Select: ' answer || break
    case "$answer" in
      1) inspect_host ;;
      2) install_ollama ;;
      3) configure_backend ;;
      4) configure_storage ;;
      5) models_menu ;;
      6) service_menu ;;
      7) install_benchmark ;;
      8) remove_managed ;;
      0) break ;;
      *) warn 'Invalid selection.' ;;
    esac
  done
}
main() {
  case "${1:-}" in
    --help|-h) printf 'HostAI v%s: sudo bash install.sh [--inspect|--help]\n' "$VERSION"; return 0 ;;
  esac
  need_root
  detect_platform
  case "${1:-}" in
    --inspect) inspect_host ;;
    '') main_menu ;;
    *) die "Unknown option: $1" ;;
  esac
}
main "$@"
