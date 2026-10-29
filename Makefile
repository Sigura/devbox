SCRIPTS := devbox *.sh tests/*.sh telegram/*.sh telegram/scripts/*.sh

check:  ## lint + unit tests, no Docker needed (~5 s)
	shellcheck -S warning $(SCRIPTS)
	bash tests/run.sh

smoke:  ## build the image and run a real container (needs Docker)
	FIREWALL=0 bash tests/smoke_docker.sh
	FIREWALL=1 bash tests/smoke_docker.sh
	FIREWALL=proxy bash tests/smoke_docker.sh

.PHONY: check smoke
