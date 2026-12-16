# balenaSound on DietPi (no balenaCloud, no Docker)

Runs the whole stack natively under systemd. Same audio graph, same supervisor API/web UI,
same Home Assistant mDNS advertisement, multiroom included. Built for low-RAM boards such as
the Raspberry Pi Zero 2 W.

| balena service | Native unit (`balena-sound-<name>.service`) |
|---|---|
| audio | `pulseaudio` (system mode, `127.0.0.1:4317`) + `audio-route` (builds the sinks) |
| sound-supervisor | `supervisor` (Node, systemd driver instead of the balena supervisor) |
| multiroom-server / -client | `multiroom-server` / `multiroom-client` (official snapcast .deb) |
| spotify | `spotify` (Soloist) |
| airplay | `airplay` + `nqptp` (AirPlay 2 built from source) |
| bluetooth | `bluetooth` (bluez + bt-agent) |
| plex | `plex` |

`balena-sound.target` groups them all. Tidal is not ported (it is disabled in `docker-compose.yml` too).

## Quick start (automatic)

One-time, on your Mac: publish a release (needs `gh auth login`; Pis download it from GitHub):
```bash
./dietpi/release.sh 1.0.0
cp dietpi/provision/balena-sound.conf.example dietpi/provision/balena-sound.conf   # fill in, gitignored
```
**New Pi** - flash DietPi to the SD card, leave it mounted, then either fill in the ignored
`dietpi/provision/balena-sound.conf` and run the script, or use its interactive prompts:
```bash
./dietpi/provision/prepare-sd.sh --interactive /Volumes/<boot-partition>
```
Interactive setup asks for hostname, Wi-Fi, timezone, SSH public key, sound mode, and balenaSound settings.
The optional fixed multiroom master prompt accepts an IPv4 address; leave it blank for automatic election.
Passwords and API keys are entered without echo. Alternatively, keep using a settings file:
```bash
./dietpi/provision/prepare-sd.sh /Volumes/<boot-partition>
```
Put the card in the Pi and power on. DietPi runs its unattended first-boot setup, then installs
balenaSound from the latest release and starts it. Progress:
`ssh root@<host>` then `tail -f /var/log/balena-sound-firstboot.log`.
The log is stored persistently at `/var/lib/balena-sound-firstboot.log` (`/var/log/...` is a symlink,
since DietPi may mount `/var/log` in temporary RAM). The settings file (Soloist key, Wi-Fi) is deleted
from the boot partition after use.

**Pi that is already running** (SSH as root):
```bash
./dietpi/fleet/fleet.sh bootstrap kitchen.local
```
This installs, configures, starts, and adds the host to `hosts.txt`. The device name defaults to the host name.

**Updates after that:** publish a new release with `./dietpi/release.sh 1.0.1`. Pis with `UPDATE_AUTO=1`
(the default) pick it up within ~6h and roll back by themselves if unhealthy. To update right now,
use `fleet.sh push` (below).

Not verified on real hardware yet: the DietPi automation keys were checked against the shipped
`dietpi.txt`, and `prepare-sd.sh` was tested on a fake boot partition, but no Pi has run the first boot.

## Configuration

Variable names are the balena dashboard names ([customization](./03-customization.md)). Settings
live in two files on each device; `local.env` is read second, so it wins.

| File | Scope | Typical content |
|---|---|---|
| `/etc/balena-sound/balena-sound.env` | fleet-wide | `SOUND_MODE`, `SOUND_MULTIROOM_*`, `SOUND_*_LATENCY`, `SOUND_VOLUME`, `SOLOIST_*`, `SOUND_DISABLE_*` |
| `/etc/balena-sound/local.env` | this device only, never overwritten | `SOUND_DEVICE_NAME`, `AUDIO_OUTPUT`, `SOUND_ENABLE_SOUNDCARD_INPUT`, `BALENA_DEVICE_UUID`, per-device overrides |

After editing either file: `systemctl restart balena-sound.target`.

### Provisioning file (`balena-sound.conf`)

`prepare-sd.sh` and `fleet.sh bootstrap` read one `KEY=value` file (copy `provision/balena-sound.conf.example`;
gitignored). It is read **once, at install**. Changing it later does nothing to a Pi that is already set up;
use `fleet.sh set` or edit the env files.

| In `balena-sound.conf` | Ends up in |
|---|---|
| `SOUND_*`, `SOLOIST_*`, `AUDIO_*` | `balena-sound.env` (fleet-wide) |
| `SOUND_DEVICE_NAME`, `AUDIO_OUTPUT`, `SOUND_ENABLE_SOUNDCARD_INPUT`, `BALENA_DEVICE_UUID` | `local.env` |
| `LOCAL_<NAME>` (e.g. `LOCAL_SOUND_MODE=MULTI_ROOM_CLIENT`) | `local.env` as `<NAME>` |
| `UPDATE_REPO`, `UPDATE_AUTO`, `INSTALL_ARGS`, `HOSTNAME_NEW`, `WIFI_*`, `TIMEZONE`, `SSH_PUBKEY`, `ROOT_PASSWORD` | provisioning only |

Values are read literally (never executed), so keys and passwords may contain `| $ & "`.
`SOUND_MODE` must be `MULTI_ROOM`, `MULTI_ROOM_CLIENT` or `STANDALONE`; anything else aborts provisioning.

### Multiroom

- **Default:** `SOUND_MODE=MULTI_ROOM`. Leave `SOUND_MULTIROOM_MASTER` unset and the device that starts
  playing announces itself as master over the supervisor's fleet sync; the others follow it. This needs
  UDP broadcast/multicast between the devices, i.e. the same LAN or VPN segment.
- **Fixed server:** set `SOUND_MULTIROOM_MASTER=<server IP>` fleet-wide (an **IP**, not a hostname - the
  supervisor compares it with device IPs; give the server a DHCP reservation). Give the server
  `LOCAL_SOUND_MODE=MULTI_ROOM` and the others `MULTI_ROOM_CLIENT`.
- `SOUND_MULTIROOM_DISALLOW_UPDATES=1` keeps the current master even if the fleet announces another.
- `SOUND_MULTIROOM_LATENCY` (ms) compensates speaker hardware delay. `SOUND_MULTIROOM_POLL_INTERVAL` (s)
  and `SOUND_COTE_DELAY` (ms) tune the fleet sync. `SOUND_SUPERVISOR_DEBUG=1` enables verbose logs.
- `POST /mode` changes the mode live but is **not saved**: it reverts to the env file after a restart.
- Devices on different networks cannot elect a master automatically; use a fixed `SOUND_MULTIROOM_MASTER`
  that is reachable from all of them (e.g. over Tailscale).

### Changing settings later (from your Mac)

```bash
./fleet.sh set SOUND_MODE=MULTI_ROOM                              # whole fleet
./fleet.sh set SOUND_MULTIROOM_MASTER=192.168.1.20                # whole fleet
./fleet.sh set LOCAL_SOUND_MODE=MULTI_ROOM_CLIENT bedroom.local   # one device's local.env
./fleet.sh push-config                                            # overwrite every device with fleet.env
```
`set` and `push-config` restart `balena-sound.target`. `push-config` replaces `balena-sound.env` on every
device with your `fleet.env`, so a value added with `set` is lost unless it is also in `fleet.env`.

## Install on a device (manual)

1. Flash DietPi, enable networking, set the hostname (this becomes the default device name).
   For audio use a USB DAC, I2S DAC or HDMI (the Zero 2 W has no analog jack).
2. Get a release tarball (see *Releases*), then on the Pi:
   ```bash
   tar xzf balena-sound-dietpi-<version>.tar.gz && cd balena-sound-dietpi
   sudo ./install.sh                 # --skip plex,bluetooth .../ --skip-airplay2 for lighter AirPlay 1
   ```
   The AirPlay 2 build takes 20-40 minutes on a Zero 2 W (temporary swap is added automatically).
   Use `--skip-airplay2` to install AirPlay 1 from apt instead.
3. Configure:
   - `/etc/balena-sound/balena-sound.env` - fleet-wide: `SOLOIST_API_KEY`, `SOUND_MODE`, latencies.
   - `/etc/balena-sound/local.env` - this device: `SOUND_DEVICE_NAME`, `AUDIO_OUTPUT`, optional `BALENA_DEVICE_UUID` (keep an old HA identity).
4. `sudo systemctl start balena-sound.target` - UI/API on `http://<host>.local/` (port `SOUND_SUPERVISOR_PORT`).

Variable names are the same as the balena dashboard variables
([customization](./03-customization.md)). Default mode is `MULTI_ROOM`.
Disable a misbehaving plugin without reinstalling: `systemctl disable --now balena-sound-plex`
or `SOUND_DISABLE_PLEX=1`.

## Home Assistant

The supervisor advertises `_balenasound._tcp` (uuid, device name, IP) and serves `/audio/playback`,
`/audio/playback/events`, `/audio/volume`, `/mode`, `/config` unchanged. The UUID is
`BALENA_DEVICE_UUID` if set, otherwise `/etc/machine-id`.

## Releases and fleet updates

Build a release (any machine with Node 14+; the result is architecture independent):
```bash
./dietpi/make-release.sh 1.0.0       # -> dist/balena-sound-dietpi-1.0.0.tar.gz + .sha256
```
Pushing a tag `dietpi-v1.0.0` does the same in GitHub Actions and publishes a GitHub release.

**Push (from your Mac, instant, you control order)** - uses SSH, so remote devices work through
Tailscale or `ProxyJump` in `~/.ssh/config`:
```bash
cd dietpi/fleet
cp hosts.example hosts.txt && cp fleet.env.example fleet.env     # both gitignored
./fleet.sh status
./fleet.sh push ../../dist/balena-sound-dietpi-1.0.0.tar.gz --canary kitchen.local
./fleet.sh push-config            # send fleet.env (Soloist key, mode...) to every device
./fleet.sh set SOUND_VOLUME=80    # one variable, all devices (or add a host)
./fleet.sh restart spotify
./fleet.sh logs kitchen.local spotify
./fleet.sh rollback [host]
```
Offline devices are reported and skipped; re-run later. A failed batch stops the rollout.
Update the multiroom master last to avoid version skew (snapcast/cote).

**Pull (device fetches by itself, works behind NAT)**:
```bash
sudo cp /etc/balena-sound/update.conf.example /etc/balena-sound/update.conf   # UPDATE_REPO=owner/repo
sudo systemctl enable --now balena-sound-update.timer     # every ~6h, randomized
```
Both modes use `/opt/balena-sound/update.sh`: verifies sha256, deploys, restarts, health-checks
(supervisor `/ping` + every enabled unit) and **rolls back automatically** on failure.

## Zero 2 W tips

- Keep `gpu_mem=16` in `/boot/config.txt`; enable zram swap via `dietpi-software`.
- If memory is tight, drop plugins first: `--skip plex`, then `--skip-airplay2`.
- The supervisor is capped (`--max-old-space-size=128`, `MemoryHigh=192M`).
- Snapserver is restarted every 6 h (`RuntimeMaxSec`), same as the balena image.

## Troubleshooting

```bash
systemctl status balena-sound.target
journalctl -u balena-sound-spotify -f
pactl -s 127.0.0.1:4317 list short sinks      # balena-sound.input/.output/snapcast + hardware
sudo systemctl restart balena-sound-audio-route   # re-pick the output card after plugging a DAC
```
Output card: set `AUDIO_OUTPUT=usb` (or `hdmi`, `headphones`, a DAC name) in `local.env`;
default order is USB > other DAC > headphones > HDMI.

## Not available natively

`/device/dtoverlay` (balenaCloud config variables) - edit `/boot/config.txt` or use `dietpi-config`.
The balenaHub `metrics:play` tag is skipped.
