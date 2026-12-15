# LidAwake

A small macOS menu bar app that keeps a MacBook running with the lid closed. The
screen locks, but Wi-Fi, downloads, builds and other jobs keep going. One click
switches it back to normal sleep.

- **Menu bar toggle.** A bolt icon means on and a moon means off. The menu also
  shows the lid state, the power source and battery level, the battery
  temperature and thermal state, and the current Energy Mode.
- **Locks on lid close.** While LidAwake is on, the menu bar app locks the
  screen as soon as the lid shuts.
- **Always awake on AC power with the lid open.** Whether LidAwake is on or off,
  a Mac that is plugged in with its lid open never idle-sleeps. You can lock the
  screen (with a hot corner or ⌃⌘Q) or let the display turn off, and Wi-Fi,
  downloads and remote sessions keep running. The toggle only changes what
  happens when the lid closes.
- **Low Power while on (optional).** Turning LidAwake on can also force Energy
  Mode to Low. Turning it off restores whatever Energy Mode you had before.
- **Battery floor.** On battery, LidAwake switches itself off at 15% so the Mac
  can sleep normally again.
- **Heat cutoff.** LidAwake also switches itself off when the battery reaches
  40°C, or when macOS reports serious thermal pressure (the chip heats up well
  before the battery does). With the lid closed, the Mac then sleeps and cools
  down. This catches a Mac left running in a bag.
- **Off when the app isn't running.** The app does the lid, battery and heat watching,
  so quitting it, logging out, restarting or shutting down turns LidAwake off
  rather than leave the Mac unable to sleep with nothing watching it. The
  plugged-in, lid-open keep-awake also stops when the app quits.
- **CLI.** `lidawake on | off | toggle | status | lowpower [on|off]`. The
  terminal and the menu always agree because both read the live `pmset` state.

## Requirements

- A MacBook running macOS 13 Ventura or later. It was developed and tested on
  macOS 26 on Apple Silicon.
- An administrator account. The installer adds a sudoers rule, explained below.
- The Xcode Command Line Tools, which provide the Swift compiler:

  ```sh
  xcode-select --install
  ```

## Install

```sh
git clone https://github.com/<owner>/LidAwake.git
cd LidAwake
./install.sh
```

The installer compiles the app on your Mac, signs it and installs it. It asks for
your password once, to install the sudoers rule. The menu bar icon appears as
soon as it finishes and comes back at every login.

macOS will show a **Background Items Added** notification. That's expected, and
it refers to LidAwake's LaunchAgent, which starts the app at login. Leave it
allowed under **System Settings → General → Login Items & Extensions**. If you
switch it off, LidAwake won't start at login.

Upgrading from a version that showed a second item called **bash** in that list?
That was the old background watcher. The installer removes it, because the app
does its job now.

Here is everything it installs, all for your user only:

| Path | What it is |
| --- | --- |
| `~/Applications/LidAwake.app` | The menu bar app |
| `~/.local/bin/lidawake` | The CLI. The app calls it to change settings. |
| `~/.local/bin/lidawake-lock` | A tiny helper that locks the screen |
| `~/Library/LaunchAgents/local.lidawake.app.plist` | Starts the app at login |
| `/etc/sudoers.d/lidawake` | Lets the app run `pmset` without a password prompt |
| `~/.local/state/lidawake/` | The app's log (`watcher.log`) and your saved Energy Mode |

Run `./install.sh` again at any time to rebuild and upgrade in place.

To use `lidawake` from a terminal, `~/.local/bin` needs to be on your `PATH`.
The installer tells you if it isn't.

### The sudoers rule

Changing sleep settings needs root. The menu bar app can't show a password
prompt every time you click it, so the installer adds a rule to
`/etc/sudoers.d/lidawake`. That rule allows your user to run exactly these eight
commands without a password, and nothing else:

```
/usr/bin/pmset -a disablesleep 0|1
/usr/bin/pmset -a lowpowermode 0|1
/usr/bin/pmset -b lowpowermode 0|1
/usr/bin/pmset -c lowpowermode 0|1
```

sudo matches the full command line, so the rule can't be used to run `pmset`
with other arguments. The installer checks the rule with `visudo -c` before
installing it. The template is in [`templates/sudoers.lidawake`](templates/sudoers.lidawake).

## Code signing

Apple Silicon Macs only run signed code. The installer handles this for you by
**ad-hoc signing** the app and the lock helper (`codesign --sign -`). The app is
compiled on your own Mac rather than downloaded, so it has no quarantine flag.
Gatekeeper won't block it and there's nothing to approve in System Settings.

### Optional: sign with your own self-signed certificate

An ad-hoc signature changes every time you rebuild, so macOS treats each build
as a new app. LidAwake doesn't currently ask for any privacy permissions, so this
doesn't affect it. You can still sign with a stable identity of your own if you
prefer, for example if you plan to extend the app:

1. Open **Keychain Access** (search for it with Spotlight).
2. From the menu, choose **Keychain Access → Certificate Assistant → Create a Certificate…**
3. Fill in the form:
   - **Name:** `LidAwake Local Signing` (any name works)
   - **Identity Type:** Self Signed Root
   - **Certificate Type:** Code Signing
4. Click **Create**, then **Done**.
5. Check that it's there:

   ```sh
   security find-identity -p codesigning
   ```

   A self-signed certificate is listed as `CSSMERR_TP_NOT_TRUSTED`. That's
   expected and doesn't stop local code signing.
6. Install with that identity:

   ```sh
   SIGN_IDENTITY="LidAwake Local Signing" ./install.sh
   ```

   The first time, macOS asks whether `codesign` may use the key. Choose
   **Always Allow**.

To confirm how the installed app is signed:

```sh
codesign -dv ~/Applications/LidAwake.app
```

## Usage

Click the menu bar icon:

- **Stay awake with lid closed**: turns LidAwake on or off.
- **Low Power Mode while on**: whether turning it on also forces Energy Mode to
  Low. This is on by default.
- **Lock Screen Now** (⌘L).
- **Quit LidAwake** (⌘Q). If LidAwake is on, this item reads **Turn Off and
  Quit LidAwake**: it turns LidAwake off first, because nothing locks the
  screen or watches the battery and temperature once the app is gone. The app comes back at the
  next login. To start it again now, run `open ~/Applications/LidAwake.app`.

From a terminal:

```sh
lidawake on            # lid close locks the screen; the Mac keeps running
lidawake off           # normal sleep; Energy Mode restored
lidawake toggle
lidawake status        # lid, screen, power, temperature, Energy Mode, idle sleep, app
lidawake lowpower off  # don't force Low Power while on
```

## Configuration

| Setting | Default | Where |
| --- | --- | --- |
| ID used for the bundle, preferences and LaunchAgent labels | `local.lidawake` | `LIDAWAKE_ID=com.example.lidawake ./install.sh` |
| Code-signing identity | ad hoc (`-`) | `SIGN_IDENTITY="…" ./install.sh` |
| Battery floor | 15% | `batteryFloor` in `src/LidAwake.swift`, and `BATTERY_FLOOR` in `src/lidawake` (which only prints it) |
| Battery temperature cutoff | 40°C | `maxBatteryTemperature` in `src/LidAwake.swift`, and `MAX_BATTERY_TEMP` in `src/lidawake` (which only prints it) |
| Lid check interval | 2 s | `lidCheckInterval` in `src/LidAwake.swift` |

If you install with a custom `LIDAWAKE_ID`, use the same value when you uninstall.
The installer won't install alongside a copy that uses a different ID. It tells
you how to upgrade that copy or remove it instead.

## Uninstall

```sh
./uninstall.sh
```

This turns LidAwake off first, which restores normal sleep and your previous
Energy Mode. It then removes the app, the CLI, the LaunchAgents, the sudoers rule,
the app's preferences and its logs.

## How it works

- **`src/lidawake`**: a bash CLI that makes every change. `on` runs
  `pmset -a disablesleep 1`, so closing the lid no longer sleeps the Mac on
  battery or AC. If Low Power is enabled, it saves your current Energy Mode and
  sets it to Low. `off` reverses both.
- **`src/LidAwake.swift`**: the menu bar app, which is also the watcher. It
  reads state from `pmset` and IOKit, and calls the CLI to change anything.
  Every 2 seconds it reads the lid sensor (`AppleClamshellState`) and locks the
  screen when the lid closes. Once a minute it checks the battery floor and
  the battery temperature (`AppleSmartBattery`'s `Temperature` in IOKit). It
  checks `ProcessInfo.thermalState` then too, and again whenever macOS reports
  a change, so it doesn't wait for the next minute when the chip heats up. If
  sleep was turned back on some other way, such as a manual `pmset`, it also
  restores the Energy Mode that `on` saved. It opts out of App Nap so those
  checks run on time.
  While the Mac is on AC power with the lid open, the app holds a
  `PreventUserIdleSystemSleep` power assertion (the same kind `caffeinate -i`
  takes), whether LidAwake is on or off. That stops idle sleep but not display
  sleep, a manual **Sleep**, or lid-close sleep, which the toggle still decides.
  The app releases the assertion as soon as the Mac goes onto battery or the
  lid closes, and macOS drops it if the app quits. On battery, the Mac
  idle-sleeps exactly as it would without the app. You can see the assertion
  with `pmset -g assertions`.
- **`src/lidawake-lock.swift`**: locks the screen immediately, like ⌃⌘Q, by
  calling `SACLockScreenImmediate` from the private `login.framework`. If that
  isn't available, the app falls back to `pmset displaysleepnow`.
- **`templates/`**: the Info.plist, LaunchAgent and sudoers templates. The
  installer fills in your username, home folder and ID.

## Troubleshooting

- **"Couldn't change the lid setting" alert**: the sudoers rule is missing or
  out of date. Run `./install.sh` again.
- **The screen doesn't lock when the lid closes**: the menu bar app does the
  locking, so check that its icon is in the menu bar (or that `lidawake status`
  says the app is `running`). Start it with `open ~/Applications/LidAwake.app`.
  If it doesn't come back at login, check that LidAwake is allowed under
  **System Settings → General → Login Items & Extensions**. The app's log is
  `~/.local/state/lidawake/watcher.log`.
- **The Mac goes to sleep and loses Wi-Fi while plugged in with the lid
  open**: this shouldn't happen while the menu bar app is running. Check that
  `lidawake status` shows `idle sleep: blocked`. `pmset -g log | grep 'Idle Sleep'`
  shows when macOS idle-slept and whether it was on AC power. On battery with
  LidAwake off, idle sleep is normal macOS behaviour. Turn LidAwake on to stay
  online there.
- **The Mac never sleeps, even after LidAwake was removed**: this happens if
  LidAwake was deleted by hand while it was on. Run
  `sudo pmset -a disablesleep 0` to fix it.

## Disclaimer

LidAwake is provided **as is, without warranty of any kind**. You use it at your
own risk. The authors are not liable for any damage, data loss or other harm that
results from using it.

- **Heat and battery.** A Mac kept awake with the lid closed keeps drawing power
  and producing heat. Don't put it in a bag, sleeve or other enclosed space, or
  on a soft surface, while LidAwake is on. The 15% battery floor and the heat
  cutoff are a convenience, not a guarantee. They only work while the menu bar
  app is running, which is why quitting the app turns LidAwake off.
- **System settings.** LidAwake changes power settings for the whole machine
  (`disablesleep`, `lowpowermode`). Always remove it with `./uninstall.sh`, which
  puts those settings back.
- **Elevated privileges.** The installer adds a passwordless sudo rule for a
  fixed set of `pmset` commands. Read [the rule](templates/sudoers.lidawake)
  before installing, and don't install on a managed or work Mac without your IT
  department's permission.
- **Private API.** Screen locking relies on an undocumented Apple API that could
  change or disappear in any macOS update.
- **Security.** LidAwake locks your screen, but a running Mac with the lid closed
  is still a running Mac, with its disk unlocked and its network connected.
  Decide for yourself whether that's acceptable where you leave it.
- **Not affiliated with Apple.** Apple, Mac, MacBook and macOS are trademarks of
  Apple Inc. This project is not affiliated with or endorsed by Apple.
