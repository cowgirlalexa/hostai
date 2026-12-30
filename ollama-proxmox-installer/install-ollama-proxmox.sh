#!/usr/bin/env bash
# Proxmox VE 9.3 / Debian 13: Ollama host deployment and controlled profile testing.
# Requires root and an Internet connection. Does not modify Proxmox network interfaces, firewall rules, VMs, or Proxmox repositories except optional Debian backports.
set -Eeuo pipefail
IFS=$'\n\t'
VERSION="1.4.3"
CONF=/etc/ollama-host-profile.conf
OVERRIDE=/etc/systemd/system/ollama.service.d/90-host-profile.conf
POWER_SERVICE=/etc/systemd/system/ollama-host-cpu-policy.service
PRELOAD_SERVICE=/etc/systemd/system/ollama-host-preload.service
PRELOAD_SCRIPT=/usr/local/libexec/ollama-host-preload
NETWORK_OVERRIDE=/etc/systemd/system/ollama.service.d/91-host-network.conf
NETWORK_CONF=/etc/ollama-host-network.conf
LOGDIR=/var/log/ollama-host-setup
BACKUPDIR=/var/backups/ollama-host-profile
BENCH=/usr/local/sbin/ollama-host-benchmark
PROFILE=""; BACKEND=""; CPU_GOV=""; CPU_EPP=""; THREADS=8; MODEL="qwen36-lcars-n5pro:latest"; KEEP_ALIVE="-1"
COLOR=$'\033[36m'; RESET=$'\033[0m'
info(){ printf '%s[INFO]%s %s\n' "$COLOR" "$RESET" "$*"; }
warn(){ printf '[WARN] %s\n' "$*" >&2; }
fail(){ printf '[ERROR] %s\n' "$*" >&2; exit 1; }
pause(){ read -r -p 'Press Enter to continue...' _ || true; }
confirm(){ local ans; read -r -p "${1} [y/N]: " ans || return 1; [[ "$ans" =~ ^[Yy]([Ee][Ss])?$ ]]; }
need_root(){ [[ $EUID -eq 0 ]] || fail 'Run as root.'; }
backup_file(){ local p="$1"; if [[ -e "$p" ]]; then mkdir -p "$BACKUPDIR"; cp -a "$p" "$BACKUPDIR/$(basename "$p").$(date +%Y%m%d-%H%M%S)"; fi; }
preflight(){
 need_root
 command -v apt-get >/dev/null || fail 'APT not found.'
 command -v systemctl >/dev/null || fail 'systemd not found.'
 if ! command -v pveversion >/dev/null; then warn 'Proxmox pveversion not found. This tool targets PVE 9.x / Debian 13.'; fi
 mkdir -p "$LOGDIR"
}
detected_cpu(){
  local detected=''
  # /proc/cpuinfo works consistently on both Proxmox hosts and Debian guests.
  if [[ -r /proc/cpuinfo ]]; then
    detected="$(awk -F: '/^model name[[:space:]]*:/ {sub(/^[[:space:]]+/, "", $2); print $2; exit}' /proc/cpuinfo)" || true
  fi
  # Use the standard human-readable lscpu output as a fallback.
  if [[ -z "$detected" ]] && command -v lscpu >/dev/null 2>&1; then
    detected="$(LC_ALL=C lscpu 2>/dev/null | awk -F: '/^Model name[[:space:]]*:/ {sub(/^[[:space:]]+/, "", $2); print $2; exit}')" || true
  fi
  printf '%s\n' "$detected"
}
show_hardware(){
 echo '=== Detected host ==='
 pveversion 2>/dev/null | head -1 || true
 uname -r
 lscpu | grep -E '^Model name:|^CPU\(s\):|^Thread\(s\) per core:' || true
 lspci -nnk | grep -A 4 -Ei 'VGA compatible controller|Display controller|3D controller' || true
 echo '=== RAM ==='; free -h | head -2
 echo '=== CPU policy ==='
 for p in /sys/devices/system/cpu/cpufreq/policy*; do
  [[ -d "$p" ]] || continue
  echo "$(basename "$p"): $(cat "$p/scaling_governor" 2>/dev/null || echo '?') / $(cat "$p/energy_performance_preference" 2>/dev/null || echo 'unsupported')"
 done
 echo '=== GPU devices ==='; ls -l /dev/dri/renderD* 2>/dev/null || true
 if command -v vulkaninfo >/dev/null; then vulkaninfo --summary 2>/dev/null | grep -E 'deviceName|driverName|driverInfo' || true; fi
 echo '=== Ollama ==='
 if command -v ollama >/dev/null; then ollama --version; systemctl is-active ollama || true; ollama ps || true; fi
}
set_profile(){
 case "$1" in
  intel13900-cpu) PROFILE="$1"; BACKEND=cpu; THREADS=8; CPU_GOV=performance; CPU_EPP=performance ;;
  intel13900-vulkan) PROFILE="$1"; BACKEND=vulkan; THREADS=8; CPU_GOV=performance; CPU_EPP=performance ;;
  intel285-cpu) PROFILE="$1"; BACKEND=cpu; THREADS=20; CPU_GOV=performance; CPU_EPP=performance ;;
  amd370-cpu) PROFILE="$1"; BACKEND=cpu; THREADS=8; CPU_GOV=powersave; CPU_EPP=balance_performance ;;
  amd370-vulkan) PROFILE="$1"; BACKEND=vulkan; THREADS=8; CPU_GOV=powersave; CPU_EPP=balance_performance ;;
  *) fail "Unknown profile: $1" ;;
 esac
 # Use per-host models; users can override to match exact existing model weights.
 case "$1" in
  intel13900-*) MODEL=qwen36-lcars-13900h:latest ;;
  intel285-*) MODEL=qwen36-lcars-285hx:latest ;;
  amd370-*) MODEL=qwen36-lcars-n5pro:latest ;;
 esac
}
select_profile(){
 local choice
 echo '1) Core i9-13900H  | CPU-only  (baseline)'
 echo '2) Core i9-13900H  | Intel Iris Xe Vulkan (experimental A/B test)'
 echo '3) Core Ultra 9 285HX | CPU-only'
 echo '4) Ryzen AI 9 HX PRO 370 | CPU-only'
 echo '5) Ryzen AI 9 HX PRO 370 | Radeon 890M Vulkan (tested)'
 echo '0) Cancel'
 read -r -p 'Choose: ' choice
 case "$choice" in
  1) set_profile intel13900-cpu;; 2) set_profile intel13900-vulkan;;
  3) set_profile intel285-cpu;; 4) set_profile amd370-cpu;;
  5) set_profile amd370-vulkan;; 0) return 1;; *) warn 'Invalid choice'; return 1;;
 esac
 local detected; detected="$(detected_cpu)"
 echo "Selected: $PROFILE | detected CPU: ${detected:-unknown}"
 case "$PROFILE" in
  intel13900-*) [[ "$detected" == *13900H* ]] || warn 'Selected a 13900H profile on a host not identifying as 13900H.' ;;
  intel285-*) [[ "$detected" == *285HX* ]] || warn 'Selected a 285HX profile on a host not identifying as 285HX.' ;;
  amd370-*) [[ "$detected" == *370* ]] || warn 'Selected an HX PRO 370 profile on another CPU.' ;;
 esac
 read -r -p "CPU inference threads [${THREADS}]: " choice
 if [[ -n "$choice" ]]; then [[ "$choice" =~ ^[1-9][0-9]*$ ]] || fail 'Threads must be a positive integer'; THREADS="$choice"; fi
 echo 'CPU power policy: 1) performance/performance  2) powersave/balance_performance  3) leave unchanged'
 local pchoice; read -r -p 'Choose [Enter = profile default]: ' pchoice
 case "$pchoice" in 1) CPU_GOV=performance; CPU_EPP=performance;; 2) CPU_GOV=powersave; CPU_EPP=balance_performance;; 3) CPU_GOV=unchanged; CPU_EPP=unchanged;; '' ) : ;; *) fail 'Invalid power policy choice';; esac
 echo "Default local model name: $MODEL"
 read -r -p 'Model tag to use/create [Enter = above]: ' choice
 [[ -z "$choice" ]] || MODEL="$choice"
 [[ "$MODEL" =~ ^[a-zA-Z0-9_.:/-]+$ ]] || fail 'Invalid model tag.'
 echo "Profile=$PROFILE backend=$BACKEND threads=$THREADS policy=$CPU_GOV/$CPU_EPP model=$MODEL"
 confirm 'Apply this profile?' || return 1
}
# Never install Debian GPU firmware packages on a Proxmox host: they may
# conflict with pve-firmware and cause APT to propose removing proxmox-ve.
# Every managed APT installation is simulated first and --no-remove is enforced.
safe_apt_install(){
 local arg sim status=0
 for arg in "$@"; do
  case "$arg" in
   firmware-intel-graphics|firmware-amd-graphics|firmware-linux*|firmware-misc-nonfree)
    warn "Refusing Debian firmware package $arg: use Proxmox pve-firmware instead."
    return 1 ;;
  esac
 done
 sim="$(mktemp)"
 if ! apt-get -s --no-remove install "$@" >"$sim" 2>&1; then
  cat "$sim" >&2
  rm -f "$sim"
  warn 'APT simulation failed; installation cancelled.'
  return 1
 fi
 if grep -Eq '^Remv ' "$sim"; then
  cat "$sim" >&2
  rm -f "$sim"
  warn 'APT simulation proposes package removal; installation cancelled.'
  return 1
 fi
 if grep -Eq '^Inst (proxmox-ve|pve-manager|pve-firmware|proxmox-default-kernel|proxmox-kernel|pve-kernel)([[:space:]]|$)' "$sim"; then
  cat "$sim" >&2
  rm -f "$sim"
  warn 'APT simulation proposes modifying protected Proxmox packages; installation cancelled.'
  return 1
 fi
 rm -f "$sim"
 DEBIAN_FRONTEND=noninteractive apt-get --no-remove install -y "$@"
}
apt_dependencies(){
 info 'Installing diagnostic and benchmark utilities (without changing Proxmox repos)'
 apt-get update
 safe_apt_install ca-certificates curl jq pciutils util-linux vulkan-tools mesa-vulkan-drivers || return 1
 # Proxmox already supplies graphics firmware through pve-firmware.
 # Debian firmware-intel-graphics and firmware-amd-graphics are intentionally
 # NOT offered: they can conflict with pve-firmware and Proxmox meta-packages.
 if [[ "$BACKEND" == vulkan ]]; then
  info 'GPU firmware: retaining Proxmox pve-firmware; Debian firmware packages will not be installed.'
 fi
}
ensure_backports(){
 local dest=/etc/apt/sources.list.d/ollama-trixie-backports.sources
 local key=/usr/share/keyrings/debian-archive-keyring.gpg
 echo '=== Debian 13 (Trixie) backports repository ==='
 echo 'Repository: http://deb.debian.org/debian  suite: trixie-backports  component: main'
 echo 'This adds a repository only. No packages will be installed or upgraded automatically.'
 # Do not create duplicate repositories if an administrator already configured backports.
 if apt-cache policy mesa-vulkan-drivers 2>/dev/null | grep -q 'trixie-backports'; then
  info 'trixie-backports is already available in the APT package index.'
  apt-cache policy mesa-vulkan-drivers | head -22
  return 0
 fi
 if grep -RqsE '(^Suites:.*trixie-backports|^[[:space:]]*deb[[:space:]].*trixie-backports)' \
   /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
  info 'An existing APT source already declares trixie-backports.'
  if confirm 'Refresh APT package indexes now?'; then apt-get update; fi
  apt-cache policy mesa-vulkan-drivers | head -22
  return 0
 fi
 [[ ! -e "$dest" ]] || { warn "Managed source file already exists at $dest; refusing to overwrite without inspection."; return 1; }
 [[ -f "$key" ]] || { warn "Debian archive keyring missing: $key"; return 1; }
 if ! confirm 'Add official Debian trixie-backports (main) and refresh APT indexes?'; then return 1; fi
 cat > "$dest" <<EOF2
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: $key
EOF2
 if ! apt-get update; then
  warn 'APT index refresh failed. Review the repo file and network connectivity before proceeding.'
  return 1
 fi
 info "Backports configured: $dest"
 apt-cache policy mesa-vulkan-drivers | head -22
}
mesa_upgrade(){
 if [[ "$BACKEND" != vulkan ]]; then warn 'Mesa upgrade is relevant for Vulkan profiles only.'; return; fi
 echo 'Current versions:'; apt-cache policy mesa-vulkan-drivers | head -25
 if ! apt-cache policy mesa-vulkan-drivers | grep -q trixie-backports; then ensure_backports || return; fi
 local sim; sim="$(mktemp)"
 if ! apt-get -s --no-remove install -t trixie-backports mesa-vulkan-drivers | tee "$sim"; then rm -f "$sim"; fail 'Simulation failed'; fi
 echo '--- Proposed package actions ---'; grep -E '^(Inst|Remv|Conf)' "$sim" || true
 if grep -q '^Remv ' "$sim"; then warn 'Simulation contains removals. Refusing automated upgrade.'; rm -f "$sim"; return 1; fi
 if grep -E '^Inst (proxmox-ve|pve-manager|qemu-server|pve-kernel|proxmox-kernel)' "$sim"; then
  warn 'Simulation contains Proxmox core changes. Refusing automated upgrade.'; rm -f "$sim"; return 1
 fi
 rm -f "$sim"
 if confirm 'Simulation has no removals or core Proxmox upgrades. Install Mesa from backports?'; then
  safe_apt_install -t trixie-backports mesa-vulkan-drivers
  info 'Restart Ollama after driver update; reboot not required for userspace Mesa changes.'
 fi
}
install_ollama(){
 if command -v ollama >/dev/null; then info "Existing Ollama: $(ollama --version 2>&1)"; if ! confirm 'Reinstall/update Ollama from official installation script?'; then return; fi; fi
 info 'Downloading official Ollama installer to a local temporary file.'
 local f; f="$(mktemp)"
 curl --proto '=https' --tlsv1.2 -fsSL https://ollama.com/install.sh -o "$f"
 echo "Installer saved as $f; SHA256: $(sha256sum "$f" | cut -d' ' -f1)"
 if ! confirm 'Execute downloaded official Ollama installer as root?'; then rm -f "$f"; return; fi
 sh "$f"
 rm -f "$f"
}
install_power(){
 if [[ "$CPU_GOV" == unchanged ]]; then info 'Leaving CPU policy unchanged'; return; fi
 if [[ -f /etc/systemd/system/cpu-performance.service ]]; then
  warn 'Existing cpu-performance.service found; disable it only if you previously installed it for this host.'
  if confirm 'Disable old cpu-performance.service?'; then systemctl disable --now cpu-performance.service || true; fi
 fi
 if [[ -f /etc/systemd/system/cpu-balanced.service ]]; then
  warn 'Existing cpu-balanced.service found; disable it only if you previously installed it for this host.'
  if confirm 'Disable old cpu-balanced.service?'; then systemctl disable --now cpu-balanced.service || true; fi
 fi
 backup_file "$POWER_SERVICE"
 cat >"$POWER_SERVICE" <<'EOF2'
[Unit]
Description=Ollama host CPU policy
After=systemd-udev-trigger.service
ConditionPathExists=/sys/devices/system/cpu/cpufreq

[Service]
Type=oneshot
EnvironmentFile=/etc/ollama-host-profile.conf
ExecStart=/bin/sh -c 'set -e; for p in /sys/devices/system/cpu/cpufreq/policy*; do [ -d "$p" ] || continue; echo "$CPU_GOV" > "$p/scaling_governor"; if [ -w "$p/energy_performance_preference" ]; then echo "$CPU_EPP" > "$p/energy_performance_preference"; fi; done'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF2
 systemctl daemon-reload
 systemctl enable ollama-host-cpu-policy.service
 systemctl restart ollama-host-cpu-policy.service
}
write_config(){
 backup_file "$CONF"
 cat >"$CONF" <<EOF2
# Auto-generated by Ollama Proxmox host installer. Used by benchmark and power service.
PROFILE=$PROFILE
BACKEND=$BACKEND
CPU_GOV=$CPU_GOV
CPU_EPP=$CPU_EPP
THREADS=$THREADS
MODEL=$MODEL
EOF2
 chmod 644 "$CONF"
}
configure_ollama(){
 command -v ollama >/dev/null || { warn 'Ollama not installed; first run Install Ollama.'; return; }
 mkdir -p "$(dirname "$OVERRIDE")"
 backup_file "$OVERRIDE"
 if [[ "$BACKEND" == vulkan ]]; then
  cat >"$OVERRIDE" <<'EOF2'
[Service]
Environment="OLLAMA_VULKAN=1"
Environment="OLLAMA_IGPU_ENABLE=1"
Environment="OLLAMA_LLM_LIBRARY=vulkan"
Environment="OLLAMA_KEEP_ALIVE=-1"
Environment="OLLAMA_NUM_PARALLEL=1"
Environment="OLLAMA_MAX_LOADED_MODELS=1"
EOF2
  if id ollama >/dev/null 2>&1; then usermod -aG render,video ollama || warn 'Unable to grant GPU groups; verify /dev/dri permissions.'; fi
 else
  cat >"$OVERRIDE" <<'EOF2'
[Service]
Environment="OLLAMA_VULKAN=0"
Environment="OLLAMA_LLM_LIBRARY=cpu"
Environment="OLLAMA_KEEP_ALIVE=-1"
Environment="OLLAMA_NUM_PARALLEL=1"
Environment="OLLAMA_MAX_LOADED_MODELS=1"
EOF2
 fi
 systemctl daemon-reload
 if systemctl is-active --quiet ollama; then
  systemctl restart ollama
 else
  info "Ollama inactive; configuration saved. Use service management (menu 9) to start it."
 fi
 sleep 2
 systemctl is-active ollama || warn 'Ollama service not active. Examine journalctl -u ollama -b.'
}
# Network management is separate from the selected compute profile; profile switches preserve it.
# Explicitly selected IPv4 addresses only. No Proxmox firewall rules are modified.
network_status(){
 echo '=== Ollama API network binding ==='
 if [[ -r "$NETWORK_CONF" ]]; then cat "$NETWORK_CONF"; else echo 'No managed binding (Ollama default: 127.0.0.1:11434)'; fi
 echo 'Effective environment (check for conflicting OLLAMA_HOST overrides):'
 systemctl show ollama.service -p Environment --no-pager 2>/dev/null || true
 echo 'Listening sockets:'
 ss -ltnp 2>/dev/null | grep -E '(:11434[[:space:]]|Local Address:Port)' || true
 echo 'Note: no firewall rules or authentication have been configured by this tool.'
}
manage_network(){
 command -v ip >/dev/null && command -v ss >/dev/null || { warn 'iproute2 is required to manage the network binding.'; return 1; }
 systemctl cat ollama.service >/dev/null 2>&1 || { warn 'Install Ollama first.'; return 1; }
 local choice bind api ip
 echo '=== Network access (API port 11434, no built-in authentication) ==='
 network_status
 echo '1) Localhost only (127.0.0.1:11434)'
 echo '2) Bind to a specific host LAN IPv4 address'
 echo '3) Listen on all IPv4 interfaces (0.0.0.0:11434; higher risk)'
 echo '4) Show binding and connectivity commands'
 echo '0) Back'
 read -r -p 'Choose: ' choice
 case "$choice" in
  1) bind=127.0.0.1:11434; api=http://127.0.0.1:11434 ;;
  2)
   echo 'IPv4 addresses configured on the Proxmox host:'
   ip -o -4 addr show scope global
   read -r -p 'Enter the exact Proxmox host LAN IPv4 (not a VM address): ' ip
   if ! [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then warn 'Invalid IPv4 address format'; return 1; fi
   if ! ip -o -4 addr show scope global | awk '{print $4}' | cut -d/ -f1 | grep -Fxq "$ip"; then
    warn 'Address is not currently assigned to the host. Refusing to configure a non-listening endpoint.'; return 1
   fi
   bind="$ip:11434"; api="http://$ip:11434"
   ;;
  3)
   warn 'All-interface binding exposes an unauthenticated API on any reachable IPv4 interface.'
   confirm 'Are network ACLs/firewall rules already in place to restrict access to trusted clients?' || return 1
   bind=0.0.0.0:11434; api=http://127.0.0.1:11434
   ;;
  4)
   echo 'Host check: curl -fsS http://127.0.0.1:11434/api/tags (localhost mode)'
   echo 'Remote check: curl -fsS http://HOST_LAN_IP:11434/api/tags (LAN/all mode)'
   echo 'Only allow trusted source IPs to TCP/11434 via the appropriate Proxmox/external firewall.'
   echo 'Do not forward TCP/11434 from the WAN; use TLS and authentication through a reverse proxy for untrusted networks.'
   return 0 ;;
  0) return 0 ;;
  *) warn 'Invalid choice'; return 1 ;;
 esac
 echo "Selected bind: $bind; host-side API URL: $api"
 warn 'Remote access is unauthenticated. This script does NOT create any firewall rules.'
 confirm 'Apply this Ollama API binding and restart the service?' || return 0
 mkdir -p "$(dirname "$NETWORK_OVERRIDE")"
 backup_file "$NETWORK_OVERRIDE"
 backup_file "$NETWORK_CONF"
 printf '[Service]\nEnvironment="OLLAMA_HOST=%s"\n' "$bind" > "$NETWORK_OVERRIDE"
 printf 'API_URL=%s\nBIND=%s\n' "$api" "$bind" > "$NETWORK_CONF"
 chmod 644 "$NETWORK_OVERRIDE" "$NETWORK_CONF"
 systemctl daemon-reload
 if systemctl is-active --quiet ollama.service; then
  systemctl restart ollama.service
  if systemctl is-enabled --quiet ollama-host-preload.service; then
   # Restart the preloader, which otherwise remains active (exited) from its last run.
   systemctl restart ollama-host-preload.service || warn 'Preload failed after bind change; check its journal.'
  fi
 else
  warn 'Service not running; binding will take effect on the next Ollama start.'
 fi
 network_status
 if [[ "$bind" == 0.0.0.0:11434 ]]; then
  echo "Remote API URL: http://YOUR_PROXMOX_LAN_IP:11434/api/tags (if routing and firewall permit)"
 elif [[ "$bind" != 127.0.0.1:11434 ]]; then
  echo "Remote API URL: $api/api/tags (if routing and firewall permit)"
 fi
}

# Manage the upstream service separately from model residency.
manage_ollama_service(){
 if ! systemctl cat ollama.service >/dev/null 2>&1; then
  warn 'Ollama systemd unit not installed. Install Ollama through menu 1 first.'
  return 1
 fi
 local c
 echo '=== Ollama service / startup ==='
 systemctl is-enabled ollama.service 2>/dev/null || true
 systemctl is-active ollama.service 2>/dev/null || true
 echo '1) Enable Ollama at boot AND start it now'
 echo '2) Disable Ollama boot auto-start (leave current service running)'
 echo '3) Start Ollama now'
 echo '4) Restart Ollama now'
 echo '5) Stop Ollama now (also stops any loaded model)'
 echo '6) Show status and startup configuration'
 echo '0) Back'
 read -r -p 'Choose: ' c
 case "$c" in
  1) systemctl enable --now ollama.service ;;
  2) systemctl disable ollama.service ;;
  3) systemctl start ollama.service ;;
  4) systemctl restart ollama.service ;;
  5) confirm 'Stop Ollama (and any resident model)?' && systemctl stop ollama.service || true ;;
  6) systemctl status ollama.service --no-pager || true; systemctl show ollama.service -p Environment --no-pager || true ;;
  0) return 0 ;;
  *) warn 'Invalid choice' ;;
 esac
}

write_preload_files(){
 mkdir -p "$(dirname "$PRELOAD_SCRIPT")"
 backup_file "$PRELOAD_SCRIPT"
 cat > "$PRELOAD_SCRIPT" <<'EOF2'
#!/usr/bin/env bash
set -Eeuo pipefail
MODEL="${1:-}"
[[ -n "$MODEL" ]] || { echo 'Provide a model tag' >&2; exit 2; }
command -v curl >/dev/null && command -v jq >/dev/null || { echo 'curl and jq required' >&2; exit 2; }
BASE='http://127.0.0.1:11434'
if [[ -r /etc/ollama-host-network.conf ]]; then
 API_URL=''
 . /etc/ollama-host-network.conf
 [[ -n "${API_URL:-}" ]] && BASE="$API_URL"
fi
# Wait for Ollama to bind the local API. Avoid racing the daemon at boot.
ready=0
for attempt in {1..60}; do
 if curl -fsS --connect-timeout 1 --max-time 2 "$BASE/api/tags" >/dev/null 2>&1; then ready=1; break; fi
 sleep 2
done
((ready)) || { echo 'Ollama API unavailable after 120 seconds' >&2; exit 1; }
# Check local tags. Do NOT download missing models during boot.
local_models="$(curl -fsS --max-time 15 "$BASE/api/tags")"
if ! jq -e --arg model "$MODEL" '.models[]? | select(.name == $model or .model == $model)' <<< "$local_models" >/dev/null; then
 echo "Model '$MODEL' not installed locally. Download or create it before enabling preload." >&2
 exit 1
fi
request="$(jq -nc --arg model "$MODEL" '{model:$model,keep_alive:-1,stream:false}')"
response="$(curl -fsS --max-time 300 -H 'Content-Type: application/json' -d "$request" "$BASE/api/generate")"
if jq -e '.error != null' <<< "$response" >/dev/null; then jq -r '.error' <<< "$response" >&2; exit 1; fi
# Confirm model is resident; no guess based solely on HTTP 200.
loaded="$(curl -fsS --max-time 15 "$BASE/api/ps")"
if ! jq -e --arg model "$MODEL" '.models[]? | select(.name == $model or .model == $model)' <<< "$loaded" >/dev/null; then
 echo "Preload completed, but '$MODEL' does not appear in /api/ps" >&2
 exit 1
fi
echo "Preloaded '$MODEL' with keep_alive=-1."
EOF2
 chmod 755 "$PRELOAD_SCRIPT"
 backup_file "$PRELOAD_SERVICE"
 cat > "$PRELOAD_SERVICE" <<'EOF2'
[Unit]
Description=Preload a locally installed Ollama model at boot
Requires=ollama.service
After=ollama.service
StartLimitIntervalSec=0

[Service]
Type=oneshot
EnvironmentFile=/etc/ollama-host-preload.conf
ExecStart=/usr/local/libexec/ollama-host-preload ${MODEL}
RemainAfterExit=yes
TimeoutStartSec=330

[Install]
WantedBy=multi-user.target
EOF2
 systemctl daemon-reload
}
# Optional boot-time model preloading. Recommended (but never forced) for
# Core i9-13900H systems used as a Home Assistant voice assistant.
preload_current_model(){
 local current=''
 [[ -r /etc/ollama-host-preload.conf ]] && current="$(sed -n 's/^MODEL=//p' /etc/ollama-host-preload.conf | head -1)"
 if [[ -z "$current" && -r "$CONF" ]]; then
  # Source the managed profile file only (root-owned, generated by this installer).
  . "$CONF"
  current="${MODEL:-}"
 fi
 printf '%s' "$current"
}
preload_check_model(){
 local selected="$1"
 [[ "$selected" =~ ^[a-zA-Z0-9_.:/-]+$ ]] || { warn 'Invalid model tag.'; return 1; }
 command -v ollama >/dev/null || { warn 'Install Ollama first (menu 1).'; return 1; }
 if ! ollama list | awk 'NR>1{print $1}' | grep -Fxq "$selected"; then
  warn "Model '$selected' is not installed locally. Install/create it with menu 3 first."
  return 1
 fi
}
preload_save_model(){
 local selected="$1"
 mkdir -p /etc
 backup_file /etc/ollama-host-preload.conf
 printf 'MODEL=%s\n' "$selected" > /etc/ollama-host-preload.conf
 chmod 644 /etc/ollama-host-preload.conf
}
manage_preload(){
 local choice selected current
 echo '=== Automatic model preload (optional) ==='
 if [[ -r "$CONF" ]] && grep -q '^PROFILE=intel13900-' "$CONF"; then
  echo 'RECOMMENDED: Enable boot preload for Core i9-13900H + Home Assistant voice use.'
  echo 'Historical testing showed ~10 seconds of avoidable cold model-loading latency.'
  echo 'A resident model consumes RAM; reserve capacity for Proxmox VMs.'
 fi
 current="$(preload_current_model)"
 echo "Selected model: ${current:-not configured}"
 echo "Boot preload: $(systemctl is-enabled ollama-host-preload.service 2>/dev/null || true)"
 echo '1) Enable automatic boot preload (recommended for 13900H + Home Assistant)'
 echo '2) Disable automatic boot preload (leave resident model loaded)'
 echo '3) Select/change preload model'
 echo '4) Preload selected model now (manual)'
 echo '5) Show preload status and resident models'
 echo '0) Back'
 read -r -p 'Choose: ' choice
 case "$choice" in
  1)
   command -v ollama >/dev/null || { warn 'Install Ollama first (menu 1).'; return 1; }
   current="$(preload_current_model)"
   [[ -n "$current" ]] || { warn 'Select a preload model using option 3 first.'; return 1; }
   if ! systemctl is-enabled --quiet ollama.service; then
    warn 'Ollama must start at boot for preload to work.'
    if confirm 'Enable and start Ollama.service automatically?'; then
     systemctl enable --now ollama.service
    else
     warn 'Preload not enabled. Enable Ollama auto-start using menu 9 first.'
     return 1
    fi
   fi
   systemctl is-active --quiet ollama.service || systemctl start ollama.service
   preload_check_model "$current" || return 1
   write_preload_files
   preload_save_model "$current"
   if systemctl restart ollama-host-preload.service; then
    systemctl enable ollama-host-preload.service
    info "Automatic preload enabled for '$current' (keep_alive=-1)."
   else
    warn 'Preload failed; boot startup not enabled by this action. See journalctl -u ollama-host-preload.service -n 40.'
    return 1
   fi
   ;;
  2)
   systemctl disable --now ollama-host-preload.service 2>/dev/null || true
   info 'Boot preload disabled. The Ollama service and any currently resident model are unchanged.'
   ;;
  3)
   command -v ollama >/dev/null || { warn 'Install Ollama first (menu 1).'; return 1; }
   echo 'Available installed models:'
   ollama list || true
   read -r -p "Model tag [${current:-none}]: " selected
   [[ -n "$selected" ]] || selected="$current"
   [[ -n "$selected" ]] || { warn 'No model selected.'; return 1; }
   preload_check_model "$selected" || return 1
   preload_save_model "$selected"
   info "Preload model selection saved: '$selected'."
   if systemctl is-enabled --quiet ollama-host-preload.service; then
    write_preload_files
    if systemctl restart ollama-host-preload.service; then
     info 'Automatic preload remains enabled; new model loaded now.'
    else
     warn 'Model saved, but immediate preload failed. Examine the preload service journal.'
     return 1
    fi
   else
    echo 'Automatic boot preload is currently disabled; choose option 1 to enable it.'
   fi
   ;;
  4)
   current="$(preload_current_model)"
   [[ -n "$current" ]] || { warn 'Select a model using option 3 first.'; return 1; }
   command -v ollama >/dev/null || { warn 'Install Ollama first.'; return 1; }
   systemctl is-active --quiet ollama.service || systemctl start ollama.service
   preload_check_model "$current" || return 1
   write_preload_files
   preload_save_model "$current"
   # A manual run does not enable automatic preload at boot.
   if systemctl restart ollama-host-preload.service; then
    info "Model '$current' preloaded; boot preload setting was not changed."
   else
    warn 'Immediate preload failed; check journalctl -u ollama-host-preload.service -n 40.'
    return 1
   fi
   ;;
  5)
   echo "Boot preload: $(systemctl is-enabled ollama-host-preload.service 2>/dev/null || true)"
   echo "Selected model: $(preload_current_model)"
   systemctl status ollama-host-preload.service --no-pager 2>/dev/null || true
   echo 'Resident models:'
   ollama ps 2>/dev/null || true
   ;;
  0) return 0 ;;
  *) warn 'Invalid choice' ;;
 esac
}

create_bench(){
 cat >"$BENCH" <<'EOF2'
#!/usr/bin/env bash
# Reproducible API benchmark. NOT identical to the historical N5 37,544-byte prompt.
# Example: ollama-host-benchmark --model qwen36-lcars-13900h:latest --backend vulkan --threads 8 --repeat 6 --prompt /root/original-benchmark-prompt.txt
set -Eeuo pipefail
MODEL=""; BACKEND="unknown"; THREADS=8; RUNS=6; PROMPT=""; OUT=""; NUM_CTX=8192; MAX_TOKENS=256
if [[ -r /etc/ollama-host-profile.conf ]]; then
 # Safe assignment-only file written by the installer; never source arbitrary external files.
 . /etc/ollama-host-profile.conf
 BACKEND="$BACKEND"; THREADS="$THREADS"
fi
usage(){ echo 'Usage: ollama-host-benchmark [--model TAG] [--backend cpu|vulkan] [--threads N] [--repeat N] [--prompt PATH] [--output PATH] [--ctx N]'; exit 1; }
while (($#)); do
 case "$1" in
  --model) MODEL="$2"; shift 2;; --backend) BACKEND="$2"; shift 2;;
  --threads) THREADS="$2"; shift 2;; --repeat) RUNS="$2"; shift 2;;
  --prompt) PROMPT="$2"; shift 2;; --output) OUT="$2"; shift 2;;
  --ctx) NUM_CTX="$2"; shift 2;; *) usage;;
 esac
done
[[ -n "$MODEL" ]] || usage
[[ "$THREADS" =~ ^[1-9][0-9]*$ && "$RUNS" =~ ^[1-9][0-9]*$ && "$NUM_CTX" =~ ^[1-9][0-9]*$ ]] || usage
command -v jq >/dev/null && command -v curl >/dev/null || { echo 'Need jq and curl' >&2; exit 1; }
BASE=http://127.0.0.1:11434
if [[ -r /etc/ollama-host-network.conf ]]; then
 API_URL=''
 . /etc/ollama-host-network.conf
 [[ -n "${API_URL:-}" ]] && BASE="$API_URL"
fi
if [[ -n "$PROMPT" ]]; then [[ -r "$PROMPT" ]] || { echo "Cannot read $PROMPT" >&2; exit 1; }; PROMPT_TEXT="$(cat "$PROMPT")"
else
 # Constant default prompt across all profiles. Create a user-supplied file for original cross-machine comparison.
 PARA='Proxmox host status: The kernel, cpufreq policy, machine types, bridge configuration, PCI topology, integrated GPU, kernel scheduler, storage IO, memory pressure, networking, and HA automation tool calls must be assessed. Answer the final request precisely with prioritized operational recommendations, distinguishing measurement from hypothesis. '
 PROMPT_TEXT=""; for ((i=0;i<52;i++)); do PROMPT_TEXT+="$PARA"; done
 PROMPT_TEXT+=$'\nSummarize the top technical risks in five short numbered points.'
fi
printf 'Model: %s\nBackend label: %s\nInput bytes: %s\n' "$MODEL" "$BACKEND" "${#PROMPT_TEXT}"
# Unload first so every run is genuinely uncached. All benchmark calls include keep_alive:0.
curl -fsS --max-time 30 -H 'Content-Type: application/json' "$BASE/api/generate" -d "$(jq -nc --arg m "$MODEL" '{model:$m,keep_alive:0}')" >/dev/null 2>&1 || true
for ((run=1;run<=RUNS;run++)); do
 # Progress belongs on stderr so --output contains JSONL only.
 echo "===== $BACKEND RUN $run =====" >&2
 payload="$(jq -nc --arg m "$MODEL" --arg p "$PROMPT_TEXT" --argjson t "$THREADS" --argjson c "$NUM_CTX" --argjson o "$MAX_TOKENS" '{model:$m,prompt:$p,stream:false,think:false,keep_alive:0,options:{num_thread:$t,num_ctx:$c,num_predict:$o,temperature:0,seed:42}}')"
 response="$(curl -fsS --max-time 600 -H 'Content-Type: application/json' "$BASE/api/generate" -d "$payload")"
 jq -nc --arg b "$BACKEND" --arg m "$MODEL" --argjson r "$run" --argjson d "$response" '{backend:$b,model:$m,run:$r,prompt_tokens:($d.prompt_eval_count//0),cached_prompt_tokens:($d.prompt_eval_cached_count//null),prompt_tps:(if ($d.prompt_eval_duration//0)>0 then (($d.prompt_eval_count//0)*1e9/$d.prompt_eval_duration) else null end),generation_tokens:($d.eval_count//0),generation_tps:(if ($d.eval_duration//0)>0 then (($d.eval_count//0)*1e9/$d.eval_duration) else null end),load_s:(($d.load_duration//0)/1e9),total_s:(($d.total_duration//0)/1e9),done_reason:($d.done_reason//null),error:($d.error//null)}'
done | { if [[ -n "$OUT" ]]; then tee "$OUT"; else cat; fi; }
EOF2
 chmod 755 "$BENCH"
 info "Benchmark installed: $BENCH"
}
install_model(){
 command -v ollama >/dev/null || { warn 'Install Ollama first.'; return; }
 echo 'The historical Qwen3.6 LCARS model used qwen3.6:35b-a3b-q4_K_M (~23 GB), with a custom TEMPLATE/RENDERER/PARSER.'
 echo 'Only use this choice if the base model name exists in your Ollama registry.'
 if ! confirm 'Download the large base model now (~23GB; allow ample disk/RAM)?'; then return; fi
 local base='qwen3.6:35b-a3b-q4_K_M'
 read -r -p "Base model [${base}]: " answer; [[ -z "$answer" ]] || base="$answer"
 ollama pull "$base"
 local dir=/etc/ollama-host; mkdir -p "$dir"
 cat >"$dir/Modelfile" <<EOF2
FROM $base
TEMPLATE {{ .Prompt }}
RENDERER qwen3.5
PARSER qwen3.5
PARAMETER num_ctx 8192
PARAMETER draft_num_predict 0
PARAMETER presence_penalty 1.5
PARAMETER repeat_penalty 1
PARAMETER temperature 1
PARAMETER top_k 20
PARAMETER top_p 0.95
PARAMETER min_p 0
EOF2
 if confirm "Create $MODEL from this Modelfile?"; then ollama create "$MODEL" -f "$dir/Modelfile"; fi
 echo 'IMPORTANT: validate base model blob SHA256 across machines before claiming equivalent model benchmarks.'
}
verify(){
 show_hardware
 echo '=== Ollama effective environment ==='
 systemctl show ollama -p Environment --no-pager 2>/dev/null || true
 echo '=== Ollama Vulkan logs ==='
 journalctl -u ollama -b --no-pager 2>/dev/null | grep -Ei 'Vulkan|inference compute|dropping integrated|offloaded|load_tensors|failed' | tail -35 || true
 echo '=== Driver modules ==='
 lsmod | grep -E '^i915|^xe |^amdgpu' || true
 echo '=== Network binding ==='
 network_status
 echo '=== Service auto-start and model preload ==='
 systemctl is-enabled ollama.service 2>/dev/null || true
 systemctl is-enabled ollama-host-preload.service 2>/dev/null || true
 systemctl status ollama-host-preload.service --no-pager 2>/dev/null || true
 echo '=== CPU policy service ==='
 systemctl status ollama-host-cpu-policy.service --no-pager 2>/dev/null || true
 echo 'NOTE: ollama ps only shows GPU residency while a model is loaded. A zero-cache benchmark unloads it.'
 echo 'NOTE: a label of vulkan is not proof of GPU offload. Confirm the Ollama logs and a resident inference.'
}
apply_profile(){
 select_profile || return 0
 write_config
 apt_dependencies
 if [[ "$BACKEND" == vulkan ]]; then
  if [[ "$PROFILE" == amd370-vulkan ]]; then
   echo 'N5 tested result used Mesa 26.1.6. Debian stable 25.0.7 was ~17% slower in prefill.'
   if confirm 'Offer a simulation and controlled Mesa backports upgrade now?'; then mesa_upgrade; fi
  elif [[ "$PROFILE" == intel13900-vulkan ]]; then
   echo 'Intel Iris Xe GPU mode is experimental; verify Vulkan ANV device detection and compare to CPU-only.'
   if confirm 'Offer a simulated Mesa backports upgrade for Intel too?'; then mesa_upgrade; fi
  fi
 fi
 install_ollama
 install_power
 systemctl enable --now ollama.service || warn "Ollama not running; use menu 9 to diagnose/start"
 configure_ollama
 create_bench
 info 'Configuration complete. Run system diagnostics from menu item 2.'
}
switch_profile(){
 select_profile || return 0
 command -v ollama >/dev/null || { warn 'Ollama is not installed; use menu option 1 first.'; return; }
 write_config
 install_power
 configure_ollama
 info 'Existing Ollama switched to selected backend. No Ollama download, APT update, or model pull performed.'
}
restore(){
 echo 'This removes the managed CPU policy service, Ollama profile/network drop-ins, and preload.'
 confirm 'Remove managed override/service and restore default CPU governor policy on next boot?' || return
 systemctl disable --now ollama-host-cpu-policy.service 2>/dev/null || true
 systemctl disable --now ollama-host-preload.service 2>/dev/null || true
 rm -f "$POWER_SERVICE" "$OVERRIDE" "$NETWORK_OVERRIDE" "$NETWORK_CONF" "$PRELOAD_SERVICE" "$PRELOAD_SCRIPT" /etc/ollama-host-preload.conf
 systemctl daemon-reload
 if systemctl is-active ollama >/dev/null 2>&1; then systemctl restart ollama; fi
 info "Files backed up in $BACKUPDIR (if prior versions existed). No changes to Proxmox repos or installed Mesa made by restore."
}
main(){
 preflight
 while true; do
  echo
  echo '==========================================================='
  echo " Proxmox Ollama Host Setup v$VERSION"
  echo '==========================================================='
  echo '1) Select/apply hardware profile and install Ollama'
  echo '2) Inspect host, GPU, CPU policy and Ollama runtime'
  echo '3) Install/update Qwen3.6 LCARS model (optional ~23GB)'
  echo '4) Configure Debian 13 Trixie backports repository (no package upgrade)'
  echo '5) Simulate/optionally upgrade Mesa Vulkan from backports'
  echo '6) Install/update benchmark helper'
  echo '7) Switch an existing installation between CPU and Vulkan (no reinstall)'
  echo '8) Remove installer-managed CPU service / Ollama override / preload'
  echo '9) Ollama service: enable/disable boot auto-start, start/stop/restart'
  echo '10) Optional model preload at boot (recommended for 13900H + Home Assistant)'
  echo '11) Manage Ollama API network exposure (localhost / LAN IP / all interfaces)'
  echo '0) Exit'
  read -r -p 'Select: ' choice || break
  case "$choice" in
   1) apply_profile; pause;;
   2) verify; pause;;
   3) if [[ -r "$CONF" ]]; then . "$CONF"; else warn 'Apply a profile first.'; fi; [[ -n "$MODEL" ]] && install_model; pause;;
   4) ensure_backports || true; pause;;
   5) if [[ -r "$CONF" ]]; then . "$CONF"; else warn 'Apply a profile first.'; fi; mesa_upgrade || true; pause;;
   6) create_bench; pause;;
   7) switch_profile; pause;;
   8) restore; pause;;
   9) manage_ollama_service; pause;;
   10) manage_preload; pause;;
   11) manage_network; pause;;
   0) break;;
   *) warn 'Invalid choice';;
  esac
 done
}
main "$@"