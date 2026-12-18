The watchdog implements a process external to CFEngine which is responsible for identifying symptoms of pathology that result in CFEngine degrading into an inoperable non-recoverable state.

**Note**: This feature is not enabled by default.

If the class `cfe_internal_core_watchdog_enabled` is defined, the feature is
enabled and the watchdog will be active. If the class
`cfe_internal_core_watchdog_disabled` is defined, the feature is disabled and
the watchdog will not be active.

**Example enable/disable via augments:**

```json
{
  "classes": {
    "default:cfe_internal_core_watchdog_enabled": {
      "class_expressions": [ "aix::" ]
    },
    "default:cfe_internal_core_watchdog_disabled": {
      "class_expressions": [ "!cfe_internal_core_watchdog_enabled::" ]
    }
  }
}
```

## Linux and AIX watchdog

Linux (and other hosts with `/etc/cron.d` and `pgrep`) and AIX share one watchdog, a shell script rendered from `templates/watchdog.mustache` to `$(sys.bindir)/watchdog`.

When **enabled** the policy ensures that the watchdog script is present and run by cron, every minute by default: from `/etc/cron.d/cfengine_watchdog` on Linux, from root's crontab on AIX.

When **disabled** the policy ensures that the cron job is not present. On AIX the entry is identified by the trailing string `# CFEngine watchdog`.

The watchdog logs to `/var/cfengine/watchdog.log`. A run that detects nothing writes nothing to the log, so the log only grows when there is something to look at; the modification time of `/var/cfengine/watchdog.stamp` shows when the watchdog last ran. The log is rotated with the other CFEngine log files listed in `default:def.cfe_log_files`, see `default:def.mpf_log_file_max_size` and `default:def.mpf_log_file_retention`.

### Detections

Each run the watchdog checks for these symptoms:

| Detection                | Symptom                                                                                                                      |
|--------------------------|------------------------------------------------------------------------------------------------------------------------------|
| `cf_execd_not_running`   | `$(sys.bindir)/cf-execd` is executable but not running                                                                       |
| `cf_execd_duplicate`     | More than 2 `cf-execd` processes are running (cf-execd forks a child to run cf-agent, and one for each "run agent now" request while it runs) |
| `agent_timeout_logged`   | `cf-execd` logged that it terminated an unresponsive `cf-agent` (`agent_expireafter`) in `$(sys.workdir)/outputs` since the previous run |
| `agent_runtime_exceeded` | A `cf-agent` process has been running longer than 300 seconds                                                                |
| `agent_concurrency`      | More than 3 `cf-agent` processes are running at the same time                                                                |
| `lmdb_integrity`         | `cf-check diagnose` reports problems with CFEngine's embedded LMDB databases in `$(sys.statedir)`, or does not finish within 5 minutes; checked at most every 60 minutes |

Only processes running `$(sys.bindir)/cf-*` in the watchdog's own PID namespace count, so CFEngine running in containers on the host is neither detected nor acted on. Where `/proc` has no namespaces, such as on AIX, all of them count, as does a process whose namespace cannot be read. A process started through another path to the same binary, such as `cf-execd` run from `PATH`, counts too where `/proc/<pid>/exe` exists. If `ps -A` does not list the watchdog itself, the process checks are skipped and logged, rather than reporting `cf-execd` as not running.

Every detection is logged. What happens next depends on the remediations configured for it.

### Remediations

| Remediation        | Action                                                                                                         |
|--------------------|----------------------------------------------------------------------------------------------------------------|
| `snapshot`         | Record processes, the `$(sys.workdir)` file list and the watchdog log in an archive for CFEngine Support        |
| `snapshot_cores`   | Also take a core and backtrace of the processes implicated by the detection (`gencore`/`dbx` on AIX, `gcore`/`gdb` elsewhere) |
| `snapshot_state`   | Also archive `state` and `outputs` before and after remediation, leaving out a hub's PostgreSQL data in `state/pg` |
| `kill_long_agents` | Kill `cf-agent` processes running longer than the runtime threshold, checked again just before the kill        |
| `stop_daemons`     | Stop CFEngine with the service manager (systemd, or the `cfengine3` init script)                               |
| `kill_all`         | Kill every CFEngine process                                                                                    |
| `purge_outputs`    | Delete `$(sys.workdir)/outputs/*`                                                                              |
| `cf_check_repair`  | Run `cf-check repair`, which backs up CFEngine's embedded LMDB databases in `$(sys.statedir)` and removes the corrupt ones. It does not touch client data stored on an Enterprise hub (PostgreSQL) |
| `purge_lmdb`       | Delete all of CFEngine's embedded LMDB databases in `$(sys.statedir)`. Client data stored on an Enterprise hub (PostgreSQL) is not affected |
| `start_cf_execd`   | Start `cf-execd`: the `cf-execd` unit with systemd, clearing a failed state first (a masked unit is left alone), otherwise the binary directly |
| `restart_daemons`  | Restart CFEngine, retrying up to 10 times, 10 seconds apart, until `cf-execd`, `cf-serverd` and `cf-monitord` run, clearing a failed state of the units first with systemd. After the last attempt CFEngine is left as it is, not stopped |

When several detections fire in one run, their remediations are combined and each runs once, always in the order of the table above, whatever order they were listed in. This keeps a snapshot ahead of anything that destroys evidence, and stops ahead of repairs. `restart_daemons` makes `start_cf_execd` unnecessary, so only the restart runs when both are selected. `snapshot_cores` and `snapshot_state` imply `snapshot`.

`snapshot_cores` only cores the processes behind the detections that selected it.

- `cf_execd_duplicate`, `agent_timeout_logged`: the `cf-execd` processes
- `agent_runtime_exceeded`: the `cf-agent` processes over the runtime threshold
- `agent_concurrency`: all running `cf-agent` processes
- `cf_execd_not_running`, `lmdb_integrity`: no cores, as no running process is implicated (their other remediations still run)

Snapshots are written to `/var/cfengine/watchdog-archives/`. If that directory has less than 500MB free, the watchdog deletes old archives, keeping the oldest and the most recent. If there is still not enough space, the run continues without a snapshot. Snapshots are put together in that directory too, not in `/tmp`, which may be a small tmpfs, and space is checked again before each core (against the resident size of the process, and again once the core is written, removing it if it took too much), each `state` archive (against the size of `state` and `outputs`) and the final archive, so a snapshot never takes the directory below 500MB free; what does not fit is left out, or the whole snapshot is dropped. Before 3.30.0 the run was aborted instead. Archives are readable by root only.

Note that on hosts using systemd, `stop_daemons` and `restart_daemons` act on `cfengine3.service`, which on an Enterprise hub includes `cf-hub`, `cf-reactor`, PostgreSQL and Apache. Without `stop_daemons` before `kill_all`, systemd restarts killed daemons on its own about 10 seconds later.

### Defaults

On **Linux** only `cf_execd_not_running` has a remediation, `start_cf_execd`. Every other detection is logged only.

On **AIX** every detection except `lmdb_integrity`, which is logged only, runs `snapshot_cores`, `snapshot_state`, `kill_all`, `purge_outputs`, `purge_lmdb` and `restart_daemons`.

### Configuration

Set `default:def.cfe_internal_core_watchdog_remediations` to change the remediations for one or more detections. It is merged over the defaults, so detections you leave out keep their default. An empty list means detect and log only. Unknown detections and remediations are reported and ignored, as is a value that is not an object.

```json
{
  "variables": {
    "default:def.cfe_internal_core_watchdog_remediations": {
      "value": {
        "agent_runtime_exceeded": [ "snapshot", "kill_long_agents" ],
        "lmdb_integrity": [ "snapshot", "stop_daemons", "cf_check_repair", "restart_daemons" ]
      }
    },
    "default:def.cfe_internal_core_watchdog_agent_runtime_max": {
      "value": "600"
    }
  }
}
```

The thresholds can be changed with these variables, which take integers without leading zeros:

- `default:def.cfe_internal_core_watchdog_execd_procs_max`: `cf-execd` processes allowed before `cf_execd_duplicate` (default `2`). A hub that gets many "run agent now" requests may need more
- `default:def.cfe_internal_core_watchdog_agent_runtime_max`: seconds a `cf-agent` may run before `agent_runtime_exceeded` (default `300`)
- `default:def.cfe_internal_core_watchdog_agent_concurrency_max`: concurrent `cf-agent` processes allowed before `agent_concurrency` (default `3`)
- `default:def.cfe_internal_core_watchdog_min_free_kb`: free space in KB required to write a snapshot (default `500000`)
- `default:def.cfe_internal_core_watchdog_lmdb_check_interval`: minutes between `cf-check diagnose` runs for `lmdb_integrity`, as it reads every database, which is costly on a busy hub. `0` checks on every run (default `60`)

Set `default:def.cfe_internal_core_watchdog_schedule` to change when cron runs the watchdog. It takes the five cron time fields (default `* * * * *`). AIX cron does not understand step values such as `*/5`, use a list such as `0,5,10,15,20,25,30,35,40,45,50,55` there. A value that is not five fields, or on AIX has step values, is ignored with a warning.

```json
{
  "variables": {
    "default:def.cfe_internal_core_watchdog_schedule": {
      "value": "*/5 * * * *"
    },
    "default:def.cfe_internal_core_watchdog_lmdb_check_interval": {
      "value": "1440"
    }
  }
}
```

**History:**

- cron.d: start cf-execd if not running (3.8.0)
- AIX: initially introduced with check that cf-execd is running (3.13.0)
- AIX: introduced checks for multiple instances of cf-execd, logged triggers of agent_expireafter, long running cf-agent processes, too many concurrent cf-agent processes and integrity issues identified by cf-check (3.15.0)
- The AIX and Linux watchdog implementations were merged, with remediations configurable per detection. Low free space now skips the snapshot and proceeds with the rest of the remediation instead of aborting the run, and cores are only taken of the processes implicated by a detection instead of every CFEngine process. Runs that detect nothing are no longer logged, the log is rotated with the other CFEngine logs, the cron schedule is configurable and `cf-check diagnose` runs at most every 60 minutes by default (3.30.0)

## Windows Watchdog

The Windows watchdog is implemented as a powershell script rendered via mustache template.

When **enabled** the policy ensures that the watchdog script is scheduled for execution via the windows task scheduler.

When **disabled** the policy ensures that the there it no scheduled task named `CFEngine-watchdog`.

The watchdog logs to `$(sys.workdir)/watchdog.log` (`C:\Program Files\Cfengine\watchdog.log`). Note, this log file is **not** automatically rotated or purged.

**History:**

- Initially introduced with check to terminate any cf-agent processes that have been running for longer than 5 minutes. (3.17.0)
