# Docker versions (workstation and laptop)
With a Docker context, your laptop's Docker client talks to the workstation's Docker daemon, so the
two have to be close enough in version. A client newer than the daemon can handle stops with:
```
Error response from daemon: client version 1.52 is too new. Maximum supported API version is 1.41
```
Docker 29.0–29.2 clients don't step down below API 1.44 (Docker 25); 29.3 and later go down to API
1.40 (Docker 19.03) ([release notes](https://docs.docker.com/engine/release-notes/29/), 29.0.0 and
29.3.0; the client may also say `API version 1.41 is not supported by this client`). `devbox doctor`
on the workstation shows its API version and warns when it's older than either. To compare both ends, run on the laptop:
```bash
docker --context workstation version --format '{{.Client.Version}} (API {{.Client.APIVersion}}) → {{.Server.Version}} (API {{.Server.APIVersion}})'
```
**Fix: upgrade Docker on the workstation** (the containers stop while Docker restarts; images, volumes
and `~/.claude` stay; `devbox up` afterwards). On Ubuntu, from Docker's apt repository:
1. `doctor` also warns when `docker-ce` is built for another Ubuntu release than the one running
   (`…~ubuntu-focal` on 24.04 "noble"): an OS upgrade left Docker's repository behind, so apt never
   offered a newer Docker. Remove the old entry (`grep -rn download.docker.com /etc/apt/sources.list
   /etc/apt/sources.list.d/`) and add the current one as in
   [Docker's install guide](https://docs.docker.com/engine/install/ubuntu/).
2. `sudo apt-get update && sudo apt-get install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`
   (remove Ubuntu's `docker-compose-v2` and the retired `docker-scan-plugin` first if you have them).
3. GPUs: `sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker`.
4. `devbox doctor`, then `devbox up` in each project.

**Stopgap on the laptop**, when the workstation can't be upgraded yet: pin the client's API to the
daemon's, for example `DOCKER_API_VERSION=1.41 docker --context workstation ps`. VS Code started
from the desktop doesn't see your shell's variables, so give Dev Containers a wrapper:
`printf '#!/bin/sh\nDOCKER_API_VERSION=1.41 exec /usr/bin/docker "$@"\n' > ~/bin/docker-ws && chmod +x ~/bin/docker-ws`,
then `"dev.containers.dockerPath": "/home/you/bin/docker-ws"` in your user settings. If the client
still refuses it, update the laptop's Docker to 29.3 or later (API 1.40 and up) or install an older
client.
