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

## Repo

| Path | Purpose |
| --- | --- |
| `device.local.txt` | Real IP, MAC, hostnames, SSH user (gitignored) |
| `docs/device-info.md` | Last probe output, regenerated with `mise run probe` |
| `scripts/probe.sh` | Probes the machine (SSH banner, ports, process-compose) |
| `mise.toml` | `probe`, `ssh` and `test` tasks |

## Quick start

```bash
cp device.local.example.txt device.local.txt   # fill in the real values
mise run probe    # refresh docs/device-info.md from the machine
mise run ssh      # shell into the machine
```
