# Proxmox Ollama Host Installer — 13900H / 285HX / HX PRO 370

Version **1.4.3**. **Safety hotfix:** Debian GPU firmware packages (including `firmware-intel-graphics` and `firmware-amd-graphics`) are never installed by this tool because they can conflict with Proxmox `pve-firmware`, leading APT to propose removing `proxmox-ve` and the kernel metapackages. All managed APT installs are pre-simulated and use `--no-remove`. CPU detection reads `/proc/cpuinfo` first and falls back to `lscpu`, avoiding false `detected CPU: unknown` warnings on supported hosts. A menu-driven installation, diagnostics, reversible CPU-policy selection, and Ollama CPU/Vulkan inference profile tool for a **fresh Proxmox VE 9.3 (Debian 13 Trixie)** installation. Designed to run **Ollama directly on the Proxmox host**, not in a VM. This does **not** perform Intel iGPU passthrough, SR-IOV setup, or host BIOS changes.

## Hardware profiles

| Profile | Compute backend | Starting `num_thread` | Starting power policy | Notes |
|---|---|---:|---|---|
| Intel Core i9-13900H CPU | CPU | 8 | `performance/performance` | Baseline; vary threads later. |
| Intel Core i9-13900H Iris Xe | Vulkan / Intel ANV | 8 | `performance/performance` | Experimental: benchmark against CPU and verify actual GPU offload. |
| Intel Core Ultra 9 285HX CPU | CPU | 20 | `performance/performance` | CPU baseline from prior testing, not automatically optimal on every workload. |
| AMD Ryzen AI 9 HX PRO 370 CPU | CPU | 8 | `powersave/balance_performance` | Control measurement. |
| AMD HX PRO 370 Radeon 890M | Vulkan / Mesa RADV | 8 | `powersave/balance_performance` | Measured ~542 tok/s on the original 6,870-token zero-cache test with Mesa 26.1.6. |

Each profile can override the suggested CPU governor/EPP and thread count. You can switch CPU/Vulkan profiles using **menu 7**, without reinstalling Ollama or modifying APT. Both modes are just configuration choices; if the GPU isn't detected by Vulkan, Ollama may fall back or fail. Compare logs and offload, not the benchmark label.

## Backports setup (new in v1.1)

**Menu 4 — Configure Debian 13 Trixie backports repository** works independently of a selected CPU/GPU profile. It offers to create `/etc/apt/sources.list.d/ollama-trixie-backports.sources` with Debian's official `trixie-backports` `main` repository and runs `apt-get update` after confirmation. If backports is already configured, it reports that fact without adding a duplicate. This option **does not install or upgrade any packages**. It does not change Proxmox/Ceph repositories.

**Menu 5 — Simulate/optionally upgrade Mesa Vulkan from backports** is a separate operation, available after selecting a Vulkan profile. It shows the APT simulation, refuses any removals and Proxmox core upgrades, and requires explicit confirmation before installing packages. On the AMD HX PRO 370 / Radeon 890M, our measured result improved substantially after Mesa 26.1.6; Intel Iris Xe must be tested separately.

Example of the backports source added by menu 4:

```deb822
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
```

Confirm with `apt-cache policy mesa-vulkan-drivers`. The backports version may appear at priority 100 and the stable version at 500. This is expected: backports are not used automatically for all packages.

## Ollama systemd service and optional boot-time model preload (updated in v1.4)

There are now two **separate menu controls**:

- **Menu 9 — Ollama service management:** enable Ollama at boot and start it immediately, disable boot startup without stopping the current service, start, restart, stop, or view service status. The installer uses the regular upstream `ollama.service`; it does not create a second Ollama daemon. Selecting hardware profile via menu 1 initially enables/starts Ollama; use menu 9 to change that afterward.
- **Menu 10 — Optional automatic model preload:** separately select/change an **already installed local model**, enable or disable boot preloading, preload manually, or inspect status. **When a 13900H profile is selected, enabling preload is explicitly marked RECOMMENDED for Home Assistant voice-assistant use, but is never forced.** A separate `ollama-host-preload.service` runs after `ollama.service` at boot, calls `/api/generate` with an empty prompt and `keep_alive: -1`, and checks `/api/ps` for residency. Missing models are never downloaded during boot. If Ollama boot auto-start is disabled, enabling preload offers to enable it with permission; disabling preload does not disable Ollama or unload the model.

**Suggested initial setup for 13900H:** menu 1 (CPU), menu 3 (download/create the actual model), menu 9 (ensure Ollama boot startup enabled), menu 10 → **3** (select installed model), then menu 10 → **1** (enable recommended automatic preload). Use menu 7 to switch the backend to Iris Xe Vulkan; it retains the selected model tag, and preloading continues to use the configured tag. Be aware a 23-GB model can substantially reduce free RAM for Proxmox VMs; use `free -h`, `ollama ps`, and VM memory metrics to assess impact.

The preload implementation uses `/etc/ollama-host-preload.conf`, `/usr/local/libexec/ollama-host-preload` and `/etc/systemd/system/ollama-host-preload.service`. It waits for the local Ollama API, requires the model to already be installed, and logs errors via `journalctl -u ollama-host-preload.service -b`. To test after reboot:

```bash
systemctl is-enabled ollama.service ollama-host-preload.service
systemctl status ollama-host-preload.service --no-pager
ollama ps
```

**Important:** default residency (`OLLAMA_KEEP_ALIVE=-1`) alone does not load a model at boot. The preload service performs that loading. Benchmarks with `keep_alive:0` explicitly unload the model even when preload is configured. After a benchmark, use menu 10 → **4** to preload it again. Preload happens once after boot or when explicitly restarted, not automatically after every model unload.

## Ollama network access (new in v1.3)

**Menu 11 — Manage Ollama API network exposure** separately from hardware profile selection, model preload, and service startup. This menu offers:

- **Localhost (default):** `127.0.0.1:11434`, for access only from the Proxmox host itself.
- **Selected LAN IPv4:** bind `OLLAMA_HOST=HOST_IP:11434` to an address currently assigned to the Proxmox host, for example its management/LAN bridge address. Other machines and VMs can connect using `http://HOST_IP:11434` if routing and firewall rules permit.
- **All IPv4 interfaces:** `OLLAMA_HOST=0.0.0.0:11434`, requiring an additional security confirmation. This is more exposed than binding to a specific trusted LAN address.
- **Status:** inspect effective systemd environment and listening sockets.

This installs a **separate** systemd drop-in at `/etc/systemd/system/ollama.service.d/91-host-network.conf`, so changing CPU/Vulkan profiles via menu 7 **does not erase network settings**. The selected local API endpoint is recorded in `/etc/ollama-host-network.conf`; the benchmark and boot-preload helpers read it, allowing them to work when Ollama listens only on a specific non-loopback host address. Network-binding changes restart Ollama when running (and rerun an enabled preload), briefly interrupting ongoing inference.

**Security warning:** Ollama's native API has no built-in authentication or TLS. Anyone who can reach this listening socket can issue requests and consume host resources. **The installer does not create, enable, or validate any firewall rules.** Before exposing the API, restrict incoming **TCP port 11434** to explicitly trusted VM and LAN client source addresses using the Proxmox firewall (if enabled and correctly configured) and/or upstream firewall/ACLs. Never port-forward this API to the public internet. For untrusted network access, place an authenticated TLS reverse proxy or equivalent access-control layer in front of Ollama. CORS settings (`OLLAMA_ORIGINS`) are not a substitute for authentication.

After menu 11 configuration, verify on the host:

```bash
systemctl show ollama.service -p Environment
ss -ltnp | grep 11434
curl -fsS http://HOST_LAN_IP:11434/api/tags
```

For the Home Assistant VM, configure Ollama's base URL as `http://HOST_LAN_IP:11434` (replace with the actual host IPv4). Test connectivity **from inside the VM** and check firewall source-IP permissions before enabling a voice pipeline.

## First run (13900H)

Copy `install-ollama-proxmox.sh` to a freshly installed Proxmox host and execute:

```bash
chmod +x install-ollama-proxmox.sh
bash -n install-ollama-proxmox.sh
./install-ollama-proxmox.sh
```

1. Menu **4** (optional): add official Debian backports before installing the GPU profile. No package upgrade is performed by this step.
2. Menu **2**: read hardware info and GPU PCI IDs. Make sure GPU is attached to host (`i915` driver / `/dev/dri/renderD*`).
3. Menu **1**: select **13900H CPU-only**. It offers normal diagnostic APT dependencies and official Ollama installer. CPU governors are persistent via `ollama-host-cpu-policy.service`. The Ollama override lives in `/etc/systemd/system/ollama.service.d/90-host-profile.conf`.
4. Menu **3**: optionally download the historical large Qwen3.6 base model (approximately 23 GB) and create the LCARS tag with the specified Modelfile. You can skip this if you've restored an existing model.
5. Run the CPU benchmark; record logs.
6. Menu **7**: switch to **13900H Iris Xe Vulkan**; menu **2**: verify `vulkaninfo`, Ollama Vulkan logs, model residency and offloading. Intel's Vulkan stack may benefit from a newer Mesa driver; the menu **5** offers an **optional simulated backports upgrade** which refuses removals.
7. Run exactly the same model and prompt benchmark again; record logs. Evaluate CPU-only, full/partial GPU offload, prefill, generation, model load, total latency, thermal behavior, and RAM usage.

**Comparing to the original 13900H/285HX/AMD long-context runs:** the installer benchmark's default prompt is *not* the original 37,544-byte / 6,870-token benchmark. For valid cross-install historical comparisons, transfer the original benchmark script or exact prompt file. The helper accepts `--prompt /path/to/exact-prompt.txt`.

## CPU vs Vulkan benchmark examples

The script installs `/usr/local/sbin/ollama-host-benchmark`. Call it with a prompt file and the installed profile model:

```bash
ollama-host-benchmark --model qwen36-lcars-13900h:latest --backend cpu \
  --threads 8 --repeat 6 --prompt /root/exact-benchmark-prompt.txt \
  --output /root/13900h-cpu-nocache.jsonl

# After using menu 7 to switch to Vulkan:
ollama-host-benchmark --model qwen36-lcars-13900h:latest --backend vulkan \
  --threads 8 --repeat 6 --prompt /root/exact-benchmark-prompt.txt \
  --output /root/13900h-vulkan-nocache.jsonl
```

Without `--prompt`, the helper uses a bundled deterministic workload; it can be used for local A/B CPU/GPU comparison but **not for direct comparison to prior Qwen3.6 numbers**.

For 5-run averages excluding run 1:

```bash
jq -s '.[1:] | {
  runs:length,
  avg_prefill_tps:(map(.prompt_tps) | add/length),
  avg_generation_tps:(map(.generation_tps) | add/length),
  avg_load_s:(map(.load_s) | add/length),
  avg_total_s:(map(.total_s) | add/length),
  cached_prompt_tokens:map(.cached_prompt_tokens)
}' /root/13900h-vulkan-nocache.jsonl
```

All zero-cache calls deliberately specify `keep_alive: 0`, so the model is unloaded after each request; this **overrides** `OLLAMA_KEEP_ALIVE=-1`. Cached tokens must be 0 or null (older Ollama may omit the field); `null` is not proof of no caching. To verify GPU offload, issue an ordinary model request *without* `keep_alive: 0`, then run:

```bash
ollama ps
journalctl -u ollama -b --no-pager | grep -Ei 'Vulkan|offloaded|load_tensors|inference compute|dropping integrated' | tail -60
```

Check `PROCESSOR` for GPU vs CPU and log lines such as offloaded layers. Verify hardware GPU, not software `llvmpipe`, and check actual VM RAM availability; a 23GB GGUF + KV cache on a shared-memory iGPU can affect VM memory.

## Mesa considerations

The AMD Radeon 890M was measured at ~450 tok/s prefill on Mesa 25.0.7 and ~542 tok/s on Mesa 26.1.6 under balanced power in a prior 6,870-token benchmark. **This result does not establish any performance improvement on Intel Iris Xe.** The tool optionally adds official Debian `trixie-backports` (main only), prints the complete `apt-get -s` plan, refuses package removals or core Proxmox upgrades, and asks again before installing. This is not run automatically for Intel GPU.

Debian GPU firmware packages such as `firmware-intel-graphics` require the Debian `non-free-firmware` component. The installer **does not silently change Debian components**; it reports firmware installation errors for investigation. Existing Proxmox repositories, VM definitions, Ceph sources, and Secure Boot settings are unchanged. Network API exposure is changed only by explicit menu 11 actions.

## Persistence, configuration, and rollback

- Persistent CPU policy service: `/etc/systemd/system/ollama-host-cpu-policy.service`.
- Selected profile: `/etc/ollama-host-profile.conf`.
- Ollama compute systemd drop-in: `/etc/systemd/system/ollama.service.d/90-host-profile.conf`.
- Ollama network systemd drop-in: `/etc/systemd/system/ollama.service.d/91-host-network.conf` (menu 11).
- Managed local network endpoint: `/etc/ollama-host-network.conf`.
- Original files overwritten by tool: backed up to `/var/backups/ollama-host-profile/`.
- Menu **7** switches profiles; menu **8** disables/removes the installer-managed CPU service, Ollama drop-in, and boot preload service/helper, as well as managed network binding. It does **not** uninstall packages, revert Mesa, change the active CPU policy immediately, or undo repositories. Reboot after rollback (or explicitly set the desired current CPU governor).
- The managed CPU policy is applied during boot and when the service is manually restarted. Other power-management services can override it; verify after reboot.
- Production Ollama keeps one model loaded by default with `OLLAMA_KEEP_ALIVE=-1`. The installer leaves Ollama on its **default localhost API** until you explicitly choose a network binding in menu 11. Exposing an unauthenticated API requires trusted network restrictions.

## Limitations

- No automatic performance winner selection; real measurements are required.
- No Intel oneAPI/SYCL or ROCm setup; GPU acceleration is Vulkan only.
- No GPU passthrough / SR-IOV or kernel-parameter changes.
- The same model **tag** does not guarantee identical model bytes; validate Ollama blobs/SHAs for rigorous cross-host comparisons.
- Different driver or Ollama versions can cause meaningful differences. Record `ollama --version`, `vulkaninfo`, `pveversion`, governor, model SHA, and prompt token count.
- Ollama's official upstream installer is downloaded and requires interactive confirmation before it runs with root privileges. Review upstream installer if deploying to a sensitive production host.

## Sources

- Ollama model preloading and indefinite `keep_alive`: https://docs.ollama.com/faq

- Ollama hardware/Vulkan support: https://docs.ollama.com/gpu
- Ollama Linux installation and systemd: https://docs.ollama.com/linux
- Ollama model residency and API: https://docs.ollama.com/faq
- Debian firmware for Intel GPUs: https://packages.debian.org/trixie/firmware-intel-graphics
## Proxmox firmware safety

**Never install `firmware-intel-graphics` or `firmware-amd-graphics` using this installer on Proxmox.** Proxmox supplies graphics firmware via `pve-firmware`; the standard Debian packages can cause APT to attempt removing the `proxmox-ve`, `proxmox-default-kernel`, `proxmox-kernel-*`, and `pve-firmware` packages. The Proxmox APT protection hook should stop such a transaction. Do **not** create `/please-remove-proxmox-ve`. If a transaction was blocked, first verify installed Proxmox packages before proceeding. The Intel `i915` GPU may already run Mesa ANV Vulkan without installing Debian firmware packages.

## Benchmark JSON Lines output

Since v1.4.3, `ollama-host-benchmark --output result.jsonl` writes only JSON objects to the output file; human-readable run progress is printed to stderr. If using an earlier version, recover measurements with `grep '^{' old.jsonl > old-clean.jsonl` before processing with `jq -s`. Use installer menu 6 to reinstall the updated benchmark helper after pulling repository changes.
