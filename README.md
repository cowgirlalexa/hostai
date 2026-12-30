# hostai

Host-side AI tooling for Proxmox VE.

## Ollama Proxmox installer

The menu-driven [Ollama Proxmox installer](ollama-proxmox-installer/) supports these profiles:

- Intel Core i9-13900H: CPU and experimental Intel Iris Xe Vulkan
- Intel Core Ultra 9 285HX: CPU
- AMD Ryzen AI 9 HX PRO 370 with Radeon 890M: Vulkan/CPU

Features include Debian Trixie backports management, CPU-policy tuning, Ollama service auto-start, optional persistent model preload (recommended for 13900H Home Assistant voice assistants), and configurable network listening address.

See the [installation guide](ollama-proxmox-installer/README.md) for prerequisites and safeguards.

On a freshly installed Proxmox host:

```bash
git clone https://github.com/cowgirlalexa/hostai.git
cd hostai/ollama-proxmox-installer
bash install-ollama-proxmox.sh
```

**Security:** Ollama's native API has no built-in authentication. Only expose it to trusted networks and restrict access using firewall rules or a suitable authenticated reverse proxy.

**Status:** Initial release v1.4.2. Script syntax validated; real-device installation and Intel Iris Xe Vulkan offloading still require verification.
