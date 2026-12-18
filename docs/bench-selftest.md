# Bench self-test: test payload, report, repair portal

Added 2026-12-15. **Nothing here has run on a HomePod yet.** It was built and exercised off the pod
(see "How it was checked"); the first boot on a bench pod is the real test.

## The three parts

1. **On the pod** (`nicotine/overlay/`): `homepod-selftest` runs the checks and writes one JSON report,
   `/run/homepod/selftest.json`, served at `http://172.16.42.1/cgi-bin/selftest.cgi?action=result`.
2. **On the Mac** (`scripts/pod-selftest.sh`): waits for the report over the USB link, saves it under
   `~/Documents/HomePod Hospital/Bench tests/`, and posts it to the repair portal.
3. **In the portal** (RepairDesk, `podtests.py`): files the report on the ticket whose asset has the pod's
   serial number, or holds it on the **Tests** page until it is assigned by hand.

The Mac is in the middle on purpose. The pod's Python has no TLS, the portal is HTTPS, and a tethered pod
is plugged into a Mac anyway. A pod can also post by itself to a plain `http://` portal address on the
local network: put `PORTAL_URL=` and `PORTAL_TOKEN=` in `/etc/homepod-selftest.conf` in the payload.

## Use

    bash nicotine/test-payload.sh ~/Downloads/18.3.ipsw ~/nicotine-test-payload   # once
    # HomePod Hospital > Nicotine > Import Nicotine payload... > boot the pod
    scripts/pod-selftest.sh --open                                                 # per pod

`~/.config/homepod-hospital/portal.env` holds `PORTAL_URL=` and `PORTAL_TOKEN=` (the token is made on the
portal's Tests page). `QUIET=1 bash nicotine/test-payload.sh ...` builds a payload that plays no sound.
On a normal Nicotine payload built from this repository, `scripts/pod-selftest.sh --run` starts a test by hand.

The test payload differs from a normal one only in its kernel command line: `homepod.selftest` (init starts
the test) and `homepod.nokeep` (nothing is restored from or saved to the pod's flash).

## What is checked

| area | check | how | fails when |
|---|---|---|---|
| Identity | serial, chip ID, board, WiFi and Bluetooth addresses | device tree, `homepod-ecid`, `homepod-id` | no serial came up (blank SysCfg, or the flash is not answering) |
| Boot | iBoot's boot record in the power chip | `homepod-pmu status --json` | information when it is the usual "1 error at stage 0x20" (every pod so far); warns on any other non-zero record |
| Boot | kernel log | `dmesg` | warns on `Kernel panic`, `Oops`, `BUG:`, `Internal error:`, `Unable to handle kernel`, `Call trace:`, `SError Interrupt` (whole phrases: the storage controller's `PANICLOG` line is normal) |
| System | memory, cores, I2C buses the kernel brought up, pin setup | `/proc`, `/sys`, `/dev/i2c-*`, `homepod-i2c-pins` | warns below 850 MB, not 2 cores, under 3 buses |
| System | processor temperature | thermal zones and hwmon, if the kernel has any | information only on today's kernel: it has no temperature sensor for the processor. With one, warns at 85 C |
| Wi-Fi | chip present | `wlan0` appears within 40 s | never appears |
| Wi-Fi | sees networks | `iw dev wlan0 scan` (count and strongest signal only; no names kept) | warns on zero |
| Bluetooth | controller | `hci0` appears within 45 s, and has an address within 30 s more | never appears; warns (with the Bluetooth log) when it has no address |
| Microphones | both converters answer | one byte from each CX21810 (I2C bus 1, `0x35`, `0x3b`), then its revision register `0xFC` as extra information | either one does not answer |
| Top panel | lights and touch service, keep-alive | `homepod-glow status`, `peppy-keepalive status` | warns when not running |
| Storage | flash answers | `asp*` block devices exist (sizes only) | none exist |
| Storage | settings area | `homepod-keep status` | information only |
| Audio | amplifier service, controller version, telemetry, fault events | amplifier daemon `/status` | no init, no version reply, any fault event |
| Audio | one driver at a time | through the normal playback chain: 100 Hz for 1.5 s (the crossover gives it to the woofer alone), then the same 1 kHz tone for 1 s with the player's `solo` switch on tweeter 1 to 7 in turn (`homepod-audio tune solo=N`) | the player or the solo switch refuses, or the controller reports a fault. Skipped on a sound profile without a solo switch |

It never scans an I2C bus (the web UI's Devices page says why) and never writes to the flash.

## What it cannot tell you yet

- **Whether a driver made sound.** The check passes when the amplifier controller reports no fault. Nicotine
  cannot record from the microphones yet, so the pod cannot hear itself. Listen: a low tone from the
  woofer, then the same tone moving around the seven tweeters. The portal's result page has a notes box
  for what you heard.
- **The microphones themselves, the light ring's LEDs, touch.** No automatic check. The two microphone
  converters are checked; what is behind them is not. See "Microphones" below.
- **Flash wear or bad blocks.** Only that the flash answers.

## How it was checked

- `homepod-selftest` was run on Linux against a stand-in `/proc`, `/sys` and device tree, with the **real**
  `opt/audio/homepod-audio.py` from the skeleton in its `--dry-run` mode. (The first version's driver
  check, which used that daemon's `/test-all`, was replaced on 2026-12-16: see "First pods" below.)
- `build-payload.sh`'s new step was run on the real skeleton: files in place, init hooked once, `sh -n` clean.
- `scripts/pod-selftest.sh` was run against a stand-in pod and a copy of the real portal code: one report
  filed on a ticket by serial, one left on the Tests page, a wrong token refused.

## Added later on 2026-12-15: the pod files its own report

Still **not run on a HomePod**. Same off-pod checks as above, plus the ones named here.

### Auto-push

    # once: ~/.config/homepod-hospital/portal.env
    PORTAL_URL=http://<the portal Mac's address on the shop network>:5050     # shown on the portal's Tests page
    PORTAL_TOKEN=<made on the portal's Tests page>

    bash nicotine/test-payload.sh ~/Downloads/18.3.ipsw ~/nicotine-test-payload   # bakes both into THIS payload
    scripts/setup-network.sh start --portal-only                                  # per bench session; asks for sudo
    # boot pods with the test payload: each files its own report. scripts/pod-selftest.sh shows it.
    scripts/setup-network.sh stop

- The pod posts to the portal itself and retries every 10 s for 45 minutes, so the bridge can be started
  before or after the pod boots. `selftest.cgi?action=status` shows `upload.state`
  (`waiting`, `uploaded`, `refused`, `failed`, `off`).
- `--portal-only` loads a NAT rule for one destination. A pod under test can reach the portal and nothing
  else. Plain `start` is the old behaviour (whole internet).
- The address must be numeric: the pod cannot look names up through the bridge. Give the portal Mac a fixed
  address on the router.
- The payload holds the upload token in `/etc/homepod-selftest.conf`. Do not hand that payload to anyone.
  If it gets out, press **Replace token** on the Tests page and rebuild.

### The same thing from HomePod Hospital

Nicotine tab, card **Network for the HomePod**: "Share network with the HomePod" / "Stop sharing". It runs
the same `scripts/setup-network.sh` (bundled into the app by `scripts/build-app.sh`), so the terminal
commands above and the button are interchangeable and either one can undo the other.

- macOS asks for an administrator password each time: the script loads a firewall rule and switches IP
  forwarding. Nothing is installed and nothing stays after "Stop sharing" or a restart of the Mac.
- "Repair portal only" is on by default (the script's `--portal-only`). Switch it off before starting to
  give the pod the whole internet, as the old script did.
- The card shows the pod's own word on its test: running (with the step), the verdict, and whether the
  report was filed and on which ticket. It re-reads that every 10 seconds while sharing is on.
- **"Start by itself when a HomePod comes up on the cable"** (off until you tick it; the app remembers).
  While it is on the app looks every 4 seconds for this Mac's address on the pod's USB network
  (`ifconfig`, the script's own test; nothing is sent anywhere), asks the pod once it is there, and starts
  sharing when the pod answers at 172.16.42.1. This works whichever tab is showing and however the pod was
  booted. macOS still asks for the password, but sharing stays on from one pod to the next, so that is once
  per bench session (until "Stop sharing" or a restart of the Mac), not once per pod. One try per arrival:
  a cancelled prompt, a failed start or a "Stop sharing" is not followed by another prompt until the pod
  has gone and come back. With "Repair portal only" on and no usable address in portal.env it says so
  and does not prompt.
- It reads `~/.config/homepod-hospital/portal.env` and says what is wrong with it (no address, an
  `https://` address, a name where a number is needed, no token). It never shows or stores the token.
- Because the app runs the script as root, the script no longer runs its note in `/tmp` as shell and no
  longer writes through whatever is already at that path; it reads one line of text.

What was checked, and what was not: the logic (`NetworkBridge.swift`: the command and its quoting, reading
portal.env, reading the script's and macOS's answers, the pod's status) is compiled and unit-tested on
Linux. `AppModelBridge.swift` is compiled against the real Core with a stand-in for the app model. The
script's start and stop were run with stand-ins for `pfctl`, `sysctl` and `ifconfig`. The watcher behind
"start by itself" was run as written against stand-ins for `ifconfig`, the pod's web UI, `sysctl` and
`osascript`, through a pod arriving, leaving and returning: one prompt per arrival, none while sharing is
on, none after a cancel until the pod returns, none with the option off. **Not checked:** the
card itself (SwiftUI does not build off a Mac; it is syntax-checked), the administrator prompt, and the
real firewall rule. The first build and the first press of the button on the Mac are the test.

### Who can post a result

Two locks, in this order:

1. **Only the shop's own network.** The portal answers 404 to `/api/pod-tests` for anything that arrives
   through the Cloudflare tunnel (it comes from the tunnel program on the same machine, a loopback address,
   and carries Cloudflare's headers, which a sender cannot strip), through any other proxy, or from a public
   address. From outside, the address does not exist. This does what a second, unexposed port would do,
   without a second listener to keep alive.
2. **The upload token.** For everything else on the local network.

So `PORTAL_URL` is the portal's local address for the Mac script too. `https://portal.nicsfix.com` no longer
accepts reports, by design.

### Sound: two more steps after the driver tones

- **Frequency sweeps.** `20 Hz to 20 kHz` over 18 s, then a slow `20 Hz to 500 Hz` over 14 s, at -12 dBFS,
  through the normal playback chain (all drivers, the usual processing and limiters) at `SWEEP_VOLUME`
  percent (default 50, at most 70; `SWEEP_VOLUME=60 bash nicotine/test-payload.sh ...`). This is for ears:
  buzzes, rattles, a seal that leaks at one pitch. The files are made on the pod and played with
  `homepod-chime`, the boot-sound player. Checked off the pod: the real `homepod-chime --check` accepts both.
- The one-driver-at-a-time step in front of them was rebuilt on 2026-12-16 ("First pods" below).

### Microphones: what is and is not there

- **There:** one byte is read from each of the two microphone converters (I2C bus 1, `0x35` and `0x3b`),
  then each one's revision register (`0xFC`, the first thing Apple's diagnostics driver reads) as extra
  information. Both answered on three pods out of three, so a silent one now **fails**. An answer says
  the converter is alive and on the bus, and nothing about the microphones behind it.
- **Not there: recording.** Nicotine has no capture path, and the kernel has no sound support at all
  (`# CONFIG_SOUND is not set`). The `/sound`, `cnxt,cx21810` and `apple,t7000-mca` nodes in the device
  tree are placeholders this project wrote from Apple's device tree to record the wiring (the source says
  so: `/* placeholder */`, `[NODRV]`). Setting `/sound` to "okay" changes nothing: no driver matches.
- What those nodes do give: the microphones (six far-field, one internal) go through two CX21810
  four-channel converters into serial audio port MCA2 (`i2s@20a0a8000`), eight 32-bit slots.
- What makes recording reachable: Apple's own diagnostics firmware has a driver for the converter, and it
  is already disassembled in `diagsstuffnic/diags-disasm` (module 170). Its power-up is a plain list of
  register writes. That list, and what is still unknown on the processor side, is in
  `~/homepod/NOTE-2026-12-16-mic-capture-cx21810.md`.
- The slot is ready: if `/usr/sbin/homepod-mic-capture --selftest` exists and prints `{"ok": true, ...}`,
  the self-test runs it and files the result under Microphones.

### Also added

Symbol lights blink (`homepod-glow icontest`: watch the + and -), USB link speed to the Mac (a slow link
points at the cable or the debug-port contacts), motion and light sensor readings when the kernel exposes them.

## 2026-12-16: first pods, and what changed (suite 2)

Two customer pods were tested on 2026-12-15 (portal tests 1 and 2: both filed themselves on the right
ticket by serial), and a bench pod was probed read-only (`bench-selftest-results-2026-12-16.md`).

**What the first reports got wrong, and the fix:**

| seen | cause | now |
|---|---|---|
| The eight driver tones came out of the whole speaker, not one driver each | the amplifier daemon's `/test-all` picks a driver by masking TDM slots. Why that does not isolate a driver on these pods is not known | the check plays through the normal chain and uses its `solo` switch, the one the playback chain's own notes say was confirmed on a pod (`solo=4` is the tweeter opposite the power cord). The service is no longer stopped and restarted. **Not yet heard on a pod** |
| "I2C buses: 0" warning on both pods | the check looked in `/sys/class/i2c-adapter`, which this kernel does not have | looks in `/sys/bus/i2c/devices`, `/sys/class/i2c-dev` and `/dev` |
| Boot record warning on both pods | `error_count=1, error_stage=32` is on all three pods looked at | information; anything else non-zero still warns |
| No temperature line at all | the kernel has no thermal driver for the processor | the report says so in one line |
| Top panel line was a raw dump | | one line: running, brightness, touch, mode |

**Left as they are:** pod 1's Bluetooth controller had no address (`00:00:00:00:00:00`) some 2.5 minutes
after boot, pod 2's was up. That warning is real. The check now waits 30 s longer first and attaches the
Bluetooth log, so the next one says why. The kernel-log check did not match the storage controller's
`PANICLOG` line (it was already case-sensitive and whole-word); it is tighter now anyway.

**Two notes on the probe file.** `homepod-chime` is in every payload, at `/usr/libexec/homepod-chime`
(not `/usr/sbin`); the sweeps played on both customer pods. And the device tree's sound nodes are
placeholders, as "Microphones" above says: the missing piece is drivers and a capture path, not a
disabled node.

**Checked off the pod** (stand-in `/proc`, `/sys`, tools that answer what the real pods answered):
the tone order (woofer with solo off, then solo 1 to 7, then both sweeps with solo off), volume set and
put back, solo back to 0 after a normal run, after a player failure and after the test is killed
half-way; a build without the solo switch and a profile without one are skipped with the reason; the
usual and an unusual boot record; a real oops in the kernel log; a controller with no address.
**Not checked:** anything on a HomePod. The revision register read is new and has not been run on one.
