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
| upnp / plex | `upnp` / `plex` |

`balena-sound.target` groups them all. Tidal is not ported (it is disabled in `docker-compose.yml` too).

## Install on a device

1. Flash DietPi, enable networking, set the hostname (this becomes the default device name).
   For audio use a USB DAC, I2S DAC or HDMI (the Zero 2 W has no analog jack).
2. Get a release tarball (see *Releases*), then on the Pi:
   ```bash
   tar xzf balena-sound-dietpi-<version>.tar.gz && cd balena-sound-dietpi
   sudo ./install.sh                 # --skip plex,upnp ... / --skip-airplay2 for lighter AirPlay 1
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
- If memory is tight, drop plugins first: `--skip plex,upnp`, then `--skip-airplay2`.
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
