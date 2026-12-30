# HostAI v2.0 — development preview

HostAI v2 is a modular, menu-driven Ollama setup and maintenance tool for **Ubuntu Linux (bare metal or VM)** and **Proxmox VE (host-native GPU access)**.

> **Status: v2.0.0-dev.** Review and dry-run on a disposable Ubuntu VM before production use. This is a development branch and does not replace the working `ollama-proxmox-installer/` v1.4 series. The installer is not a driver or SR-IOV provisioning tool.

## Install / inspect

```bash
git clone --branch feature/hostai-v2 https://github.com/cowgirlalexa/hostai.git
cd hostai
sudo bash install.sh --inspect  # read-only hardware and runtime inspection
sudo bash install.sh            # interactive setup
```

The installer supports Ubuntu (bare metal or guest) and Proxmox VE. All installation/configuration changes require explicit confirmation. Model-storage configuration requires an existing directory with at least 30 GiB available. If using an external mount under `/mnt` or `/media`, the supplied directory must already be a mount point.

## Current features

- Platform and CPU detection, GPU render nodes, Vulkan and NVIDIA inspection.
- CPU-only, experimental Intel/AMD Vulkan, or Ollama default GPU auto-detection (NVIDIA/ROCm where supported).
- Official Ollama Linux installer, downloaded to a temporary file with SHA-256 printed; execute only after user confirms.
- APT package install simulations and `--no-remove`. Debian GPU firmware packages are forbidden; Proxmox keeps `pve-firmware` under Proxmox management.
- Independent, named systemd drop-ins for backend, model storage, and LAN IPv4 binding.
- Optional persistent model preload using `keep_alive:-1`, with a dedicated boot service.
- A reusable CPU/GPU JSONL benchmark with no progress headings inside the data file; labels do not switch backends.
- Safe removal of v2-managed service settings while preserving model blobs and Ollama itself.

## Deployment recommendations

| Machine | Placement | Suggested initial backend | Notes |
| --- | --- | --- | --- |
| MINISFORUM N5 Pro / Ryzen AI 9 HX PRO 370 | Proxmox host | Radeon 890M Vulkan | Direct hardware access; manage GPU firmware with Proxmox. |
| Intel i9-13900H | Ubuntu VM on Proxmox | CPU | Historical 13900H benchmark favored 6 CPU threads for Qwen3.6 35B-A3B; guest vCPU topology differs and requires retesting. |
| MINISFORUM MS-02 Ultra / Intel 285HX | Ubuntu bare metal or VM | CPU | Benchmark thread count on its actual vCPU allocation before finalizing. |
| Other Ubuntu server | Ubuntu | CPU / Vulkan / auto | Select based on available hardware and validation. |

## Precautions

- **No automated Proxmox kernel changes, SR-IOV, VFIO, PCI passthrough, BIOS changes, CPU governor changes, firmware package installs, or Proxmox repository rewrites.**
- Proxmox APT has unique package conflicts. The tool checks simulations and uses `--no-remove` but no script can guarantee against all package-manager issues; review changes and retain backups.
- **Ollama API has no built-in authentication.** LAN binding is only for trusted networks; configure firewall restrictions separately. Default localhost mode is preferred.
- Vulkan discovery is not proof of actual model offloading. Verify after loading with `ollama ps` and `journalctl -u ollama`.
- Persistent preloading retains model memory and competes with VM/host workloads. Enable only where appropriate.
- `--backend` in the benchmark is metadata only; change the actual Ollama service backend via the installer before measuring.
- For comparing previously recorded 13900H and N5 results, use the exact same original benchmark prompt; the fallback prompt here is deliberately not treated as equivalent.
- Removing v2-managed configuration does not uninstall Ollama, remove models, revoke group membership, or change existing vendor-installed drivers.

## Project structure

```text
install.sh                 interactive entrypoint
lib/common.sh              package safeguards and helpers
lib/platform.sh            Ubuntu/Proxmox and device discovery
lib/ollama.sh              installation, backend, storage, API, cleanup
lib/models.sh              model pulls and optional preload
lib/benchmark.sh           installs benchmark CLI
bin/hostai-benchmark       standalone JSONL benchmark
tests/smoke.sh             syntax and no-root-change smoke checks
ollama-proxmox-installer/  preserved legacy v1.4 installer
```

## Verification

```bash
bash tests/smoke.sh
```

No real-device install has been performed with v2 yet. Start with Ubuntu VM testing, then validate N5 Pro host-native Vulkan on a controlled maintenance window.

Reference: [Ollama Linux installation](https://docs.ollama.com/linux), [Ollama GPU support](https://docs.ollama.com/gpu), [Proxmox firmware guidance](https://github.com/proxmox/pve-docs/blob/master/firmware-updates.adoc).
