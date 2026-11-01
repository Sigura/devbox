# Windows and WSL2
devbox runs inside a WSL2 distro (Ubuntu) as on Linux; `devbox doctor` checks the points below.
Not yet tried on a real machine: tell us what breaks.
- **Everything in the distro**: clone devbox and the projects into `~` with the distro's git, and
  install conda there. A project on `/mnt/c` is slow and file modes (`chmod 600` on tokens) don't
  hold. Line endings are LF whatever `core.autocrlf` says (`.gitattributes`).
- **Docker Engine in the distro** (recommended): turn on systemd, `[boot]` `systemd=true` in
  `/etc/wsl.conf`, then `wsl --shutdown`. Without it `/` is a private mount and `devbox up` fails
  ("not a shared or slave mount": the live mounts at `/mnt/devbox` need a shared one);
  `sudo mount --make-rshared /` after each start also does. For VS Code, set
  `dev.containers.executeInWSL` so Dev Containers finds this Docker.
- **Docker Desktop** (WSL integration on) works too, but `devbox mount` doesn't reach the containers:
  edit `.devbox.conf` and `devbox restart` instead.
- **Firewall**: `FIREWALL=1` needs ipset in the WSL kernel. Without it every container stops at
  start; use `FIREWALL=proxy`.
- **GPUs**: the Windows NVIDIA driver plus nvidia-container-toolkit in the distro (Docker Desktop has
  it). CUDA works; EGL rendering and NVENC (`NVIDIA_CAPS` graphics, video) may not, and `devbox stats`
  can't tell which container holds GPU memory.
- **Uptime**: containers live as long as the WSL VM. Windows sleep, a reboot or `wsl --shutdown`
  stops Claude and running jobs; `devbox up --continue` picks the conversation up again.
