#!/usr/bin/env bash
# Shared helpers. All HostAI-managed artifacts have distinct names.
HOSTAI_ETC=/etc/hostai
HOSTAI_DROPIN=/etc/systemd/system/ollama.service.d/95-hostai.conf
HOSTAI_PRELOAD_UNIT=/etc/systemd/system/hostai-preload.service
HOSTAI_PRELOAD_SCRIPT=/usr/local/libexec/hostai-preload
HOSTAI_BENCH=/usr/local/sbin/hostai-benchmark
HOSTAI_CONFIG=/etc/hostai/config
msg() { printf '[HostAI] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
ask() { local reply; read -r -p "$1 [y/N]: " reply || return 1; [[ "$reply" =~ ^([Yy]|[Yy][Ee][Ss])$ ]]; }
require_command() { command -v "$1" >/dev/null || { warn "Missing utility: $1"; return 1; }; }
valid_tag() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.:/-]*$ ]]; }
# Protect Proxmox even when dependent packages change unexpectedly.
safe_apt_install() {
  local pkg sim; sim="$(mktemp)"
  for pkg in "$@"; do
    case "$pkg" in
      firmware-intel-graphics|firmware-amd-graphics|firmware-linux*|firmware-misc-nonfree)
        rm -f "$sim"; warn "Refusing conflicting Debian firmware package: $pkg"; return 1 ;;
    esac
  done
  if ! apt-get -s --no-remove install "$@" >"$sim" 2>&1; then
    cat "$sim" >&2; rm -f "$sim"; warn 'APT simulation failed; nothing installed.'; return 1
  fi
  if grep -Eq '^Remv ' "$sim"; then
    cat "$sim" >&2; rm -f "$sim"; warn 'APT proposed removing packages. Refusing.'; return 1
  fi
  if [[ "$PLATFORM" == proxmox ]] && grep -Eq '^Inst (proxmox-ve|pve-manager|pve-firmware|proxmox-default-kernel|proxmox-kernel|pve-kernel)([[:space:]]|$)' "$sim"; then
    cat "$sim" >&2; rm -f "$sim"; warn 'APT proposed modifying protected Proxmox packages. Refusing.'; return 1
  fi
  rm -f "$sim"
  DEBIAN_FRONTEND=noninteractive apt-get --no-remove install -y "$@"
}
# Atomic replacement of HostAI-only files. No touching vendor-owned units.
write_managed() {
  local target="$1" content="$2" temp
  mkdir -p "$(dirname "$target")"
  temp="$(mktemp "$(dirname "$target")/.hostai.XXXXXXXX")"
  printf '%s\n' "$content" > "$temp"
  chmod 644 "$temp"
  mv -f "$temp" "$target"
}
local_api() { printf '%s' 'http://127.0.0.1:11434'; }
