SCRIPTS := devbox *.sh tests/*.sh telegram/*.sh telegram/scripts/*.sh

# lint and test are the required gates in .agents/quality-gates.yaml; smoke is the advisory one.
lint:  ## shellcheck, no Docker needed
	shellcheck -S warning -x $(SCRIPTS)   # -x: devbox's lib/*.sh, with its variables known

test:  ## unit tests with a stub docker, no Docker needed (~5 s)
	bash tests/run.sh

check: lint test  ## lint + unit tests, no Docker needed (~5 s)

smoke:  ## build the image and run a real container (needs Docker)
	FIREWALL=0 bash tests/smoke_docker.sh
	FIREWALL=1 bash tests/smoke_docker.sh
	FIREWALL=proxy bash tests/smoke_docker.sh

.PHONY: lint test check smoke
