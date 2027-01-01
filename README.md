# setup-ryzen

Setup and notes for the **Ryzen desktop** in the homelab - the always-on
Windows machine that doubles as the NAS and a process-compose host.

The device specifics that are not sensitive (IP, MAC, hostnames) live in
`device.local.txt`, which is gitignored - this README only documents what is
safe to publish.

## Hardware

| | |
| --- | --- |
| Machine | Custom desktop, AMD Ryzen |
| Role | Homelab NAS + long-running services |
| Network | Wired Ethernet |

## Software

| | |
| --- | --- |
| OS | Windows |
| SSH | `OpenSSH_for_Windows_9.5` on port 22 |
| Remote desktop | RDP on 3389 |
| File sharing | SMB on 139/445 |
| Services | process-compose API on 9001 |

## Services running on it

| Port | Service |
| --- | --- |
| 22 | sshd (OpenSSH for Windows) |
| 139/445 | SMB - the NAS shares |
| 3389 | RDP |
| 9001 | process-compose API (`/processes`), runs `mymessages` |

## Access

- SSH on port 22 as the Windows user (see `device.local.txt`).
- The NAS share mounts on the laptop as `~/NAS` via `mount-nas.sh`
  (setup-asus repo), using credentials from `~/.smbcredentials`.

## Homelab integration

- `setup-motog8power` - DHCP reservation and DNS rewrites
  (`ryzen.home.arpa`, `ryzen.local`)
- `setup-asus` - mounts the Ryzen NAS share at `~/NAS`
- `process-compose-webui/config.yaml` - listed as the `nas` host
  (`http://<ryzen>:9001`)
- `setup-asus/utils/deploy-and-run-mymessages-to-ryzen.sh` - deploys and
  restarts `mymessages` on it

## Observability

Ryzen ships its telemetry with `otelcol-host.exe` (built from
`setup-motog8power`), deployed by `scripts/setup-otelcol.sh` and managed by
process-compose.

| Pipeline | Source | Destination |
| --- | --- | --- |
| `metrics/hostmetrics` | hostmetrics every 30s | OpenObserve Infrastructure -> Hosts `ryzen` (stream `default`) |
| `logs/homelab` | `C:/Users/rvsil/.config/process-compose/process-compose.log` + local OTLP HTTP | `homelab_logs` |
| `traces/homelab` | local OTLP HTTP on `127.0.0.1:4318` | OpenObserve traces (stream `default`) |

Key points:

- `config/otelcol.yaml` tails the log that process-compose writes itself
  (`log_location` in `process-compose.yaml`); nothing redirects or duplicates
  stdout into another log file. The collector filters out its own
  `process == "otelcol-host"` lines so it never feeds on its own errors.
- The `filelog/process_compose` receiver sets `force_flush_period: 0` (the
  default 500 ms force flush splits long JSON lines into partial fragments),
  `on_truncate: read_new` (follow in-place log truncation), and json_parser
  `on_error: send` (keep non-JSON lines as plain text instead of dropping
  them). A parsed `message` field becomes the log body.
- Resource attributes are attached by the `resource/host` processor:
  `host.name=ryzen`, `host.id=ryzen`, `host.arch=amd64`, `os.type=windows`,
  `os.description="Windows 11 (Ryzen NAS)"` and
  `deployment.environment.name=homelab` (standard OTel attribute, shown as
  `deployment_environment_name` in OpenObserve).
- Basic auth is read from `C:\Users\rvsil\.config\otelcol\.auth_b64`
  (ACL restricted, uploaded by the setup script) into
  `OPENOBSERVE_AUTH_B64` by `config/run-otelcol.ps1`; never committed.
- Deploy/update with `./scripts/setup-otelcol.sh` (`--update` also replaces
  the Windows binary). The script validates the config on the host with
  `otelcol-host.exe validate`, then restarts only `otelcol-host` through the
  Ryzen process-compose API (`POST http://127.0.0.1:9001/process/restart/otelcol-host`);
  liveness is `http://127.0.0.1:13133/`.
- `mise run test` runs `tests/test_otelcol_config.py`, which asserts the
  filelog/operator settings, resource attributes and pipeline wiring, runs
  `otelcol-host validate` when the binary is available, and exercises the
  filelog pipeline end to end (JSON line parsed, non-JSON line preserved,
  `otelcol-host` self-log dropped).

## Repo

| Path | Purpose |
| --- | --- |
| `device.local.txt` | Real IP, MAC, hostnames, SSH user (gitignored) |
| `docs/device-info.md` | Last probe output, regenerated with `mise run probe` |
| `scripts/probe.sh` | Probes the machine (SSH banner, ports, process-compose) |
| `config/otelcol.yaml` | Collector config: host metrics, process-compose log filelog, OTLP relay |
| `config/run-otelcol.ps1` | Loads `.auth_b64` into `OPENOBSERVE_AUTH_B64` and starts `otelcol-host.exe` |
| `scripts/setup-otelcol.sh` | Deploys config/binary to Ryzen, validates and restarts `otelcol-host` |
| `tests/test_otelcol_config.py` | Config invariants + `otelcol-host` validate/filelog integration tests |
| `mise.toml` | `probe`, `ssh` and `test` tasks |

## Quick start

```bash
cp device.local.example.txt device.local.txt   # fill in the real values
mise run probe    # refresh docs/device-info.md from the machine
mise run ssh      # shell into the machine
```
