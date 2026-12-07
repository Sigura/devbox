# Jobs
`devbox job -- CMD` starts `<name>-job-<date>-<time>`: the same image, env, mounts, GPUs, firewall
and secrets as Claude's container, but no Claude, no `~/.claude`, no ports and the env read-only
(the package cache too, with `PACKAGE_CACHE`: [package-cache.md](package-cache.md)).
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
devbox jobs prune --older-than 30 --keep 10 --dry-run       # finished jobs started over 30 days ago, but not the newest 10
```
A job's container is removed when the job ends. Next to its log devbox keeps the exact command
(`<job>.cmd`) and how it ended (`<job>.state`: exit code, run time, GPUs), so `devbox jobs`,
`restart` and the Telegram notice work without the container. A small process on the host
(`setsid`, survives closing the terminal) waits for each job and removes it. If that process is
gone (a reboot), `devbox jobs`, the next `devbox job`, `devbox up` and `devbox prune` remove what it left.
`restart` needs a job started by a devbox that keeps `<job>.cmd`.
`devbox prune` removes finished jobs' containers but keeps their logs; `devbox jobs prune` removes
the logs and the rest too (`--older-than DAYS`, `--keep N`; neither: every finished job; `-y` doesn't ask).
`--gpus` takes what docker takes (`all`, `none`, a count, `device=1`, `device=0,1`) and overrides
`GPUS` for that job only.

**Telegram notice.** If Telegram is set up, a finished job posts its exit code, how long it ran,
the command and the last 20 log lines to the project's topic. It goes to the chat itself if the
project has no topic yet. The process that waits for the job calls the Bot API with the bot's
token from the host. The token never enters the job container. `JOB_NOTIFY=off` turns the notice
off; the container is still removed. Its own log is `.devbox/logs/notify.log`.

**`devbox run` is not a job.** `devbox run -- CMD` starts a tmux window `job-<time>` in Claude's
container, with a log of the same name. It has no container, kept command or end of its own, so
`devbox jobs` doesn't list it and `devbox job stop|restart` say so; start what you want to restart
with `devbox job`.

## Jobs from Claude (`JOB_MCP`)
Claude gets **devbox-jobs**, an MCP server that runs on the host (the same script and bridge as
[devbox-gh](gh.md), on a socket of its own) and turns each tool into one `devbox job` command in
the project folder:

| `JOB_MCP` | tools |
|---|---|
| `restart` | `list`, `logs`, `stop`, `restart`: the jobs you started, their command and GPUs again |
| `on` | also `start`: a new command as a job, optionally with `gpus` |
| `off` | none |
| `auto` (default) | `on`; `off` when `SAMPLES_ANONYMIZE` is set |

Unless `JOB_MCP` is `off`, it also has `serve_list`, `serve_logs`, `serve_stop` and `serve_restart`
for the project's [services](#services): `serve_restart` is `devbox serve restart NAME`, and a new
or a stopped service stays yours to start.

So after a change Claude starts or restarts the bot, the service or the run itself when you ask, instead of
handing you the command. Without the tools, Claude hands you the command and names `JOB_MCP` as the way
to let it do that next time. `devbox restart` applies a changed setting; the server's log is
`.devbox/logs/jobs-mcp.log`, and `devbox doctor` says whether it runs.

**What remains.** A job sees what Claude's container may not: the full data when the samples are
anonymised, writable `RW_MOUNTS`. `restart` is not a wall in front of that either: the restarted job runs
the project's code as Claude last left it (and its command is kept in the project, which Claude
can write), and its log is Claude's to read. Hence `off` with `SAMPLES_ANONYMIZE`; set
`JOB_MCP=off` yourself wherever a job reads data that must not reach the API, and `restart` where
Claude should not start new commands on what the job mounts.

## Projects from Claude (`PROJECTS_MCP`)
`PROJECTS_MCP=on` gives Claude **devbox-projects** (the same script and bridge, on a socket of its
own): `list_projects`, the folders under `PROJECTS_ROOT` (default `~`, two levels deep) with a
`.devbox.conf` and whether a session runs for each; `start_project NAME`, `devbox up` in that
folder when none runs; `restart_project NAME`, `devbox restart` there (the container made again,
Claude continues); `stop_project NAME`, `devbox stop` when one runs. Nothing else of devbox: no
other command, flag or folder. It is what Telegram's `/projects` and `/devbox NAME [start|restart|stop]`
do for the admin (telegram/README.md).

`PROJECTS_MCP_PROJECTS=(~/telegram-bot)` in `~/.config/devbox/default.conf` limits it to the folders
it names: `PROJECTS_MCP=on` anywhere else is ignored (`devbox up` and `doctor` say so). Empty, the
default, any project may turn it on. A project's own `.devbox.conf` can't set it (`devbox` warns and
keeps the machine's).

It is `off` by default: a project with it can start, restart and stop any other project's session, and that session
runs Claude with that project's own mounts and settings. Turn it on only where Claude may do that;
`devbox restart` applies it. The server's log is `~/.devbox/projects/<container>.log`, `devbox up`'s
own is `<project>/.devbox/logs/projects-up.log`.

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
no Claude. Unlike a job, it can forward ports, Docker restarts it when it fails (also after a reboot,
`--restart unless-stopped`) until you stop it, and it sends no Telegram notice. A command that exits 0
is finished: `serve ls` shows it so, its container idles and doesn't run it again, and Claude may stop
it without asking when its work needs it gone.
```bash
devbox serve legacy --port 8000 -- ./scripts/start.sh legacy-server
devbox serve                       # service, state, restarts, ports, command
devbox serve logs -f legacy        # .devbox/logs/<project>-serve-legacy.log, a line per (re)start
devbox serve restart legacy        # the same container again: its command, ports and GPUs, the project's files as they are now
devbox serve stop legacy           # stops and removes the container; the log stays
```
- `--port N` forwards `127.0.0.1:N` to the same port in the container, so the server has to listen
  on `0.0.0.0` there. A port in Claude's `PORTS` can't also be a service's: Docker refuses the second.
- Starting a name that is already running fails; stop it first. A stopped or finished one is replaced.
- `restart` keeps the container, so a changed setting, image or port needs `serve stop` and `serve` again.
- The firewall applies as for jobs: hosts the server talks to (a database, an API) go into
  `ALLOW_DOMAINS` or `devbox net allow HOST`, which also reaches running services in proxy mode.
- `devbox down` leaves services running; `devbox reset` and `devbox clean` remove them.

## NUMA and locked memory (`CAP_ADD`, `MEMLOCK`)
A model offloaded to the CPU (llama.cpp, KTransformers) on a host with several NUMA nodes wants its
memory spread over them and locked. Docker's defaults refuse both: `numactl --interleave=all` fails
with `set_mempolicy: Operation not permitted` (mbind, set_mempolicy and move_pages need `SYS_NICE`),
and `ulimit -l` is 8192 KiB, so `--mlock` can't lock the model. Both settings are off by default:
```bash
CAP_ADD=( SYS_NICE )   # SYS_NICE: NUMA placement; IPC_LOCK: the other one devbox allows; any other stops devbox
MEMLOCK=unlimited      # docker --ulimit memlock=-1:-1
```
- They apply alike to Claude's container, jobs and services. `devbox restart` applies a change to
  Claude's container and a new job gets it (`job restart` makes a new container too), but `serve restart`
  keeps the container: `serve stop NAME` and `serve NAME … -- CMD` again.
- The capabilities reach your processes (Claude's session, the job's or service's command and what
  they start) as ambient capabilities; a `devbox sh` or `docker exec` shell doesn't get them, its
  `ulimit -l` still is the container's.
- `devbox doctor` shows both on a host with more than one NUMA node, and what a failing check needs.
- Check in a job: `devbox job -- sh -c 'numactl --interleave=all true && echo ok; ulimit -l'` gives
  `ok` and `unlimited` (numactl: `APT_PACKAGES=( numactl )`).
