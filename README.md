# UGREEN NAS

A UGREEN NAS in the [Omarchy](https://omarchy.org) bar: volume usage beside the icon, and a card with everything else (storage, RAID, disks, CPU, memory, network, Docker containers, shared folders), plus actions.

![The card](preview.png)

Not affiliated with UGREEN. Built for UGOS Pro (Debian-based). It reads only standard Linux interfaces (`/proc`, `/sys`, `mdadm`, `smartctl`, `docker`), so most Linux NAS boxes work too.

## What it shows

- **Bar**: the icon and the main volume's usage (or CPU, or download rate). Orange on a warning, red on an alert or when the NAS can't be reached.
- **Card** (left click):
  - model, OS, uptime, IP
  - CPU usage, load and temperature, memory, each `/volumeN`, network throughput and link speed, fans
  - RAID arrays (healthy, degraded, resync progress)
  - each disk: temperature, SMART health, power-on hours, reallocated sectors*
  - Docker containers with start, stop and restart*
  - shared folders: open SSH in the folder, copy its `smb://` address
  - actions: web interface, SSH terminal, copy IP, reboot and shut down* (click twice to confirm), Wake-on-LAN when the NAS is off
- **Right click** refreshes, **middle click** opens the web interface.
- **Notifications** when the NAS goes offline, comes back, or a new alert appears (RAID degraded, SMART failure, volume nearly full, hot disk or CPU). They can be turned off.

\* needs the optional helper, below.

## Install

```bash
omarchy plugin add https://github.com/arthur-pbty/omarchy-ugreen-nas.git --enable
omarchy bar set arthur-pbty.ugreen-nas host 192.168.1.20   # your NAS
omarchy bar set arthur-pbty.ugreen-nas user yourname       # your NAS account
```

### 1. SSH key

The plugin connects with SSH key authentication only and never stores a password. Turn on SSH in UGOS (*Control Panel → Terminal → SSH*), then copy your key once:

```bash
ssh-copy-id yourname@192.168.1.20
```

If the key is refused, the card shows a button that runs this for you.

### 2. Optional: the root helper

Without it you get everything except SMART data, Docker and power actions. Those need root on the NAS, and the plugin gets it only through one small script, [`nas/omarchy-nas-helper`](nas/omarchy-nas-helper). The script accepts a fixed list of commands (`smart <disk>`, `docker-ps`, `docker start|stop|restart <name>`, `reboot`, `poweroff`) and validates every argument. Read it before installing it.

From the plugin folder:

```bash
cd ~/.config/omarchy/plugins/arthur-pbty.ugreen-nas
f=$(ssh yourname@192.168.1.20 'f=$(mktemp) && cat > "$f" && echo "$f"' < nas/omarchy-nas-helper)
ssh -t yourname@192.168.1.20 "sudo install -o root -g root -m 0755 $f /usr/local/sbin/omarchy-nas-helper && rm $f"
ssh -t yourname@192.168.1.20 'echo "yourname ALL=(root) NOPASSWD: /usr/local/sbin/omarchy-nas-helper" | sudo tee /etc/sudoers.d/omarchy-nas && sudo chmod 0440 /etc/sudoers.d/omarchy-nas && sudo visudo -c'
```

The plugin picks it up on the next refresh. It runs it with `sudo -n`, which never prompts.

## How it works

On each refresh (every 30 seconds, every 5 seconds while the card is open), [`bin/collect.sh`](bin/collect.sh) is piped to the NAS over SSH (`ssh nas bash -s < collect.sh`). It runs as your normal user, reads `/proc` and `/sys`, and prints tab-separated records that the plugin parses and bounds. Nothing is installed on the NAS except the optional helper. The SSH connection is reused between refreshes (`ControlMaster`, socket in `~/.cache/arthur-pbty.ugreen-nas/`, which also remembers the NAS's MAC address for Wake-on-LAN).

Dependencies on your computer: `ssh`, `python3` (Wake-on-LAN), `wl-copy`, `xdg-open`, `xdg-terminal-exec`, all part of Omarchy.

## Settings

Set them with `omarchy bar set arthur-pbty.ugreen-nas <key> <value>`:

| Key | Default | |
|---|---|---|
| `host` | | NAS IP or hostname |
| `user` | | SSH account. Blank uses `~/.ssh/config` |
| `port` | `22` | SSH port |
| `refreshIntervalSec` | `30` | 10 to 600 |
| `webUrl` | `https://<host>:9443/` | web interface |
| `barLabel` | `volume` | `volume`, `cpu`, `network` or `none` |
| `volumeWarnPercent` | `90` | |
| `cpuTempWarn` | `75` | °C |
| `diskTempWarn` | `50` | °C |
| `notifications` | `On` | `On` or `Off` |

## Keyboard and scripts

```bash
omarchy-shell arthur-pbty.ugreen-nas toggle     # open or close the card, e.g. from a Hyprland binding
omarchy-shell arthur-pbty.ugreen-nas status     # one-line summary
omarchy-shell arthur-pbty.ugreen-nas refresh
omarchy-shell arthur-pbty.ugreen-nas diagnose   # connection state as JSON
```

## Remove

```bash
omarchy plugin remove arthur-pbty.ugreen-nas
rm -rf ~/.cache/arthur-pbty.ugreen-nas
```

If you installed the helper, remove it from the NAS:

```bash
ssh -t yourname@192.168.1.20 'sudo rm /etc/sudoers.d/omarchy-nas /usr/local/sbin/omarchy-nas-helper'
```

## Development

- `node test/run.js` runs the parser, alert and input-validation tests.
- `omarchy bar set arthur-pbty.ugreen-nas previewFile test/sample.txt` shows the card with sample data, without a NAS. Set it to `""` to go back.

## License

MIT
