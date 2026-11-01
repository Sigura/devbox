# Jobs
`devbox job -- CMD` starts `<name>-job-<date>-<time>`: the same image, env, mounts, GPUs, firewall
and secrets as Claude's container, but no Claude, no `~/.claude`, no ports and the env read-only.
The output goes to `.devbox/logs/<job>.log` (same path inside and out).
```bash
devbox job --gpus device=1 -- python train.py --epochs 50   # GPU 1 only; GPUS stays for Claude
devbox jobs                                                 # name, running / exit N, started, ran, GPUs, log
devbox job logs -f 101500                                   # follow until it ends (ID: timestamp suffix or name)
devbox job stop 101500                                      # SIGTERM, SIGKILL after 30 s
```
`--gpus` takes what docker takes (`all`, `none`, a count, `device=1`, `device=0,1`) and overrides
`GPUS` for that job only. `devbox prune` removes finished job containers; their logs stay, and
`devbox jobs` still lists them as `removed`.

**Telegram notice.** If Telegram is set up, a finished job posts its exit code, how long it ran,
the command and the last 20 log lines to the project's topic. It goes to the chat itself if the
project has no topic yet. A small process on the host (`setsid`, survives closing the terminal)
waits for the job, then calls the Bot API with the bot's token. The token never enters the job
container. `JOB_NOTIFY=off` turns it off. Its own log is `.devbox/logs/notify.log`.

## Samples and patient data
Claude builds and tests the scripts on samples; you run them on the full data with
`devbox job -- …` (or `devbox run -- …`). Anything Claude reads goes to the API, so samples from patient data must be
anonymised:
- **`SAMPLES_ANONYMIZE`**: a command run on the host for each picked sample, with IN and OUT as
  `$1 $2`, e.g. `python scripts/anonymize.py "$1" "$2"`. Claude sees only the output, and the
  dataset isn't mounted into the container at all.
- Or keep an **anonymised folder inside the project** and sample from it; nothing extra gets
  mounted.
