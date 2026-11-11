# Jobs
`devbox job -- CMD` starts `<name>-job-<date>-<time>`: the same image, env, mounts, GPUs, firewall
and secrets as Claude's container, but no Claude, no `~/.claude`, no ports and the env read-only.
With role `ml`, a job (or service) refuses to start until Claude's container has installed conda on
its first start ([Project env](env.md)).
The output goes to `.devbox/logs/<job>.log` (same path inside and out).
```bash
devbox job --gpus device=1 -- python train.py --epochs 50   # GPU 1 only; GPUS stays for Claude
devbox jobs                                                 # name, running / exit N, started, ran, GPUs, log, command
devbox jobs --running                                       # only the running ones
devbox job logs -f 101500                                   # follow until it ends (ID: timestamp suffix or name)
devbox job attach                                           # = logs -f on the newest; Ctrl+C detaches, the job goes on
devbox job logs -n 100 101500                               # the last 100 lines
devbox job sh 101500 -- nvidia-smi                          # a command (or, without --, a shell) inside a running job
devbox job stop 101500                                      # SIGTERM, SIGKILL after 30 s
devbox job restart 101500                                   # the same command and GPUs as a new job (stops it first)
devbox job rm 101500                                        # a finished job's log and what devbox kept of it
```
A job's container is removed when the job ends. Next to its log devbox keeps the exact command
(`<job>.cmd`) and how it ended (`<job>.state`: exit code, run time, GPUs), so `devbox jobs`,
`restart` and the Telegram notice work without the container. A small process on the host
(`setsid`, survives closing the terminal) waits for each job and removes it. If that process is
gone (a reboot), `devbox jobs`, the next `devbox job` and `devbox prune` remove what it left.
`restart` needs a job started by a devbox that keeps `<job>.cmd`.
`--gpus` takes what docker takes (`all`, `none`, a count, `device=1`, `device=0,1`) and overrides
`GPUS` for that job only.

**Telegram notice.** If Telegram is set up, a finished job posts its exit code, how long it ran,
the command and the last 20 log lines to the project's topic. It goes to the chat itself if the
project has no topic yet. The process that waits for the job calls the Bot API with the bot's
token from the host. The token never enters the job container. `JOB_NOTIFY=off` turns the notice
off; the container is still removed. Its own log is `.devbox/logs/notify.log`.

## Samples and patient data
Claude builds and tests the scripts on samples; you run them on the full data with
`devbox job -- …` (or `devbox run -- …`). Anything Claude reads goes to the API, so samples from patient data must be
anonymised:
- **`SAMPLES_ANONYMIZE`**: a command run on the host for each picked sample, with IN and OUT as
  `$1 $2`, e.g. `python scripts/anonymize.py "$1" "$2"`. Claude sees only the output, and the
  dataset isn't mounted into the container at all.
- Or keep an **anonymised folder inside the project** and sample from it; nothing extra gets
  mounted.

## Services
`devbox serve NAME -- CMD` runs a server the way `devbox job` runs a job: its own container
`<project>-serve-NAME`, with the same image, env (read-only), mounts, GPUs, firewall and secrets, and
no Claude. Unlike a job, it can forward ports, Docker restarts it when it exits (also after a reboot,
`--restart unless-stopped`) until you stop it, and it sends no Telegram notice.
```bash
devbox serve legacy --port 8000 -- ./scripts/start.sh legacy-server
devbox serve                       # service, state, restarts, ports, command
devbox serve logs -f legacy        # .devbox/logs/<project>-serve-legacy.log, a line per (re)start
devbox serve stop legacy           # stops and removes the container; the log stays
```
- `--port N` forwards `127.0.0.1:N` to the same port in the container, so the server has to listen
  on `0.0.0.0` there. A port in Claude's `PORTS` can't also be a service's: Docker refuses the second.
- Starting a name that is already running fails; stop it first. A stopped one is replaced.
- The firewall applies as for jobs: hosts the server talks to (a database, an API) go into
  `ALLOW_DOMAINS` or `devbox net allow HOST`, which also reaches running services in proxy mode.
- `devbox down` leaves services running; `devbox reset` and `devbox clean` remove them.
