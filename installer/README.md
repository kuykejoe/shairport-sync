# shairport-sync AP2 Installer

One-shot installer for **shairport-sync with AirPlay 2 (AP2) and multi-room support** on Linux Mint 22.x, Ubuntu 24.04+ and Debian 12+ (including Debian 13 trixie).

## What it does

1. Installs all required build dependencies via `apt`
2. Builds and installs [nqptp](https://github.com/mikebrady/nqptp) — the AirPlay 2 timing daemon
3. Builds shairport-sync from source with `--with-airplay-2`
4. Writes a baseline `/etc/shairport-sync.conf`
5. Enables and starts `nqptp` as a system service
6. Enables and starts `shairport-sync`, either as a system service (headless) or as a systemd **user** service for your desktop login (see below)

## Requirements

- Linux Mint 22.x, Ubuntu 24.04+ or Debian 12+
- `sudo` / root access
- Internet connection (fetches nqptp and build deps)

## Quick start

```bash
# Clone and run
git clone https://github.com/kuykejoe/shairport-sync.git
cd shairport-sync
sudo bash installer/install.sh

# Or pull just the script and run
wget https://raw.githubusercontent.com/kuykejoe/shairport-sync/master/installer/install.sh
sudo bash install.sh
```

## Options

| Flag | Default | Description |
|------|---------|-------------|
| `--name NAME` | system hostname | AirPlay receiver name visible on Apple devices |
| `--output TYPE` | `auto` | Audio backend: `auto`, `alsa`, `pulseaudio`, `pipewire` |
| `--service MODE` | `auto` | `auto`, `system` (runs at boot as the `shairport-sync` user) or `user` (runs in your desktop login) |
| `--user NAME` | the `sudo` user | Desktop user that owns the user service |
| `--help` | — | Show usage |

### Desktop vs headless (`auto`)

On a desktop such as KDE, GNOME or Cinnamon, audio goes through PipeWire (or PulseAudio), which runs inside your login session. A system service runs as a different user and can't reach it. With the `alsa` backend that shows up as:

```
fatal error: An unrecoverable error, "output_device_error_2", has been detected.
```

So when the installer finds PipeWire or PulseAudio running for the user who invoked `sudo`, it builds the matching backend and installs shairport-sync as a **user service** in `~/.config/systemd/user/`. It also disables the system-wide service so the two don't clash. A user service runs only while that user is logged in. If you want it to start at boot without logging in, run `sudo loginctl enable-linger <user>`.

On a headless machine (no sound server running), `auto` uses `alsa` and a system service, as before.

### Examples

```bash
# Custom name, PipeWire output
sudo bash installer/install.sh --name "Living Room" --output pipewire

# PulseAudio with default hostname
sudo bash installer/install.sh --output pulseaudio
```

## After installation

```bash
# System service (headless)
systemctl status shairport-sync
journalctl -u shairport-sync -f
sudo systemctl restart shairport-sync

# User service (desktop) -- run as yourself, no sudo
systemctl --user status shairport-sync
journalctl --user -u shairport-sync -f
systemctl --user restart shairport-sync

# nqptp is always a system service
systemctl status nqptp

# Edit config (then restart the service as above)
sudo nano /etc/shairport-sync.conf
```

The receiver name set during install appears in the AirPlay menu on iOS/macOS. Open **Music → AirPlay** or swipe up on Control Center to find it.

## Multi-room / AirPlay 2 notes

Multi-room sync is managed by the `nqptp` daemon (runs on UDP ports 319 and 320). Make sure your firewall allows those ports if you have one configured:

```bash
sudo ufw allow 319/udp
sudo ufw allow 320/udp
```

## Updating

```bash
cd shairport-sync
git pull
sudo bash installer/install.sh
```

The installer is idempotent — re-running it rebuilds and reinstalls cleanly.

## Upstream

This repo is a fork of [mikebrady/shairport-sync](https://github.com/mikebrady/shairport-sync). To sync with upstream:

```bash
git fetch upstream
git merge upstream/master
```
