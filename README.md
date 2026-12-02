# Windows-Level Suspend-then-Hibernate for Fedora 44

This project provides automated setup and rollback scripts for enabling Windows-style **Suspend-then-Hibernate** on Fedora 44 (Workstation Edition) with Btrfs, LUKS encryption, and systemd.

## How it Works
1. **Sleep Phase (Fast Resume)**: When you close the lid or trigger sleep on battery, the laptop suspends to RAM immediately.
2. **Timer / Battery Alarm**: The hardware RTC wakes the laptop after 120 minutes (or if the battery drains low), writes your RAM state into an encrypted Btrfs swapfile on the SSD, and powers off completely (`HibernateMode=shutdown`). The default ACPI S4 "platform" mode can keep USB/wake circuitry powered and was measured draining ~0.7 W (~1.7%/hour) while "hibernated".
3. **AC Power Bypass**: If plugged into the charger, the laptop stays suspended indefinitely (no unnecessary hibernation).
4. **Suspend Button Too**: GNOME's and COSMIC's *Suspend* buttons, COSMIC's idle auto-suspend and `systemctl suspend` bypass logind's lid/key settings, so the script overrides `systemd-suspend.service` to suspend-then-hibernate as well.
5. **Lock → Sleep (optional)**: On battery, locking the screen (Super+L on GNOME, Super+Escape on COSMIC) suspends after 30 seconds idle. If an external keyboard/mouse wakes it and nobody unlocks, it goes back to sleep after another 30 seconds. On AC power, locking never sleeps (downloads/builds keep running).
6. **Sleep Battery Report (optional)**: A systemd sleep hook records battery level before/after every sleep. When you unlock after waking, a notification shows how long it slept, whether it hibernated, and how much battery it used. Run `sleep-report` for the full history.
7. **USB Can't Wake It (optional)**: `usb-wake-guard.service` turns off wakeup for external USB devices and for the USB controllers (xHCI, Thunderbolt/USB4) before every sleep and restores it on resume, so a bumped mouse or keyboard, or a dock, can't wake the laptop. Only the built-in PS/2 or I2C keyboard and trackpad, power button and lid still can. Bluetooth mice (the radio is on USB) can't wake it either. If your built-in keyboard or trackpad is a USB device, use `--no-usb-guard`.
8. **Hibernate at 5% Battery (opt-in)**: While suspended, systemd already hibernates when the battery drops to 5%. With `--battery-hibernate`, a UPower drop-in makes an *awake* laptop hibernate at 5% too (UPower's default action fires at 2%). Re-running the script without the flag keeps it; the disable script removes it.
9. **Swap Sized to Your RAM**: The swapfile is sized automatically to installed RAM (rounded up) + 1GB, e.g. 16GB RAM → 17GB, 32GB RAM → 33GB. If an existing swapfile is too small (e.g. after a RAM upgrade), re-running the script recreates it and updates the resume offset in every boot entry. Override with `--swap-size=N`.
10. **Zero Performance Lag**: Fedora's default `zram0` (in-memory swap) remains at priority 100, while the SSD swapfile is set to priority 10. The SSD is only used for hibernation, never for normal daily multitasking.

---

## Requirements
- **Fedora** (tested on 44 Workstation) with **Btrfs** root on **LUKS** encryption (Fedora's default encrypted install). The script checks `/etc/os-release` and refuses to run on other distributions or on Fedora Atomic (Silverblue, Kinoite, ...), whose read-only `/usr` and rpm-ostree kernel args it can't configure. Other Fedora versions get a warning.
- **Secure Boot disabled.** On Fedora, Secure Boot turns on kernel lockdown, which blocks hibernation. The script checks this and stops with a message if hibernation isn't allowed.
- Free disk space for the swapfile (RAM + 1GB) plus 4GB headroom.
- **GNOME or COSMIC** for `lock-sleep` and the unlock notification (they need the desktop's lock state and idle time). The script detects the desktop and, on anything else (KDE, etc.), skips them automatically; suspend-then-hibernate itself works on any desktop. On COSMIC, `lock-sleep` uses `swayidle` for idle time; the script installs it when run from a COSMIC session.
- The sleep battery log reads `energy_now`, or `charge_now` × `voltage_now` on batteries that only report charge (e.g. many Dells). On desktops without a battery it records nothing.

---

## Files

- `enable-suspend-then-hibernate.sh`: Creates the swapfile, configures resume offsets, updates dracut/grub, and sets systemd sleep rules.
- `disable-suspend-then-hibernate.sh`: Completely reverts all changes (including the helpers below) and returns the system to default Fedora settings.
- `files/`: Helpers installed by the enable script:
  - `lock-sleep`, `lock-sleep.service` → `/usr/local/bin/`, `/etc/systemd/user/` (enabled globally)
  - `sleep-notify`, `sleep-notify.service` → `/usr/local/bin/`, `/etc/systemd/user/` (enabled globally)
  - `session-lib.sh` → `/usr/local/lib/suspend-then-hibernate/` (lock and idle detection for GNOME and COSMIC, used by `lock-sleep` and `sleep-notify`)
  - `usb-wake-guard`, `usb-wake-guard.service` → `/usr/local/bin/`, `/etc/systemd/system/` (system service, wanted by `sleep.target`)
  - `sleep-report` → `/usr/local/bin/`
  - `sleep-battery-hook` → `/usr/lib/systemd/system-sleep/sleep-battery` (logs to `/var/log/sleep-battery.log`)

---

## Usage

### 1. Enable (or Adjust Delay)
Run interactively (you will be prompted to enter the desired delay in minutes):
```bash
sudo bash enable-suspend-then-hibernate.sh
```

Or pass the delay directly as an argument (e.g. 60 minutes, 90 minutes, 180 minutes):
```bash
sudo bash enable-suspend-then-hibernate.sh 60
```

Set the swapfile size yourself (in GB) instead of sizing it to RAM:
```bash
sudo bash enable-suspend-then-hibernate.sh 30 --swap-size=40
```

Hibernate at 5% battery while awake too (UPower drop-in in `/etc/UPower/UPower.conf.d/`):
```bash
sudo bash enable-suspend-then-hibernate.sh 30 --battery-hibernate
```

Skip the optional helpers with `--no-lock-sleep`, `--no-sleep-report` and/or `--no-usb-guard`:
```bash
sudo bash enable-suspend-then-hibernate.sh 30 --no-lock-sleep
```

### 2. Test
Test direct hibernation:
```bash
sudo systemctl hibernate
```
Test two-stage suspend-then-hibernate:
```bash
sudo systemctl suspend-then-hibernate
```
See how much battery each sleep used:
```bash
sleep-report
```

### 3. Revert (if ever needed)
```bash
sudo bash disable-suspend-then-hibernate.sh
```

---

## Tips
- **Lenovo ThinkPads**: disable *Config → USB → Always On USB* in the BIOS (F1 at boot) to minimise drain while hibernated.
- Closing the lid within ~30s of a wake is ignored by logind (`HoldoffTimeoutSec`), so the laptop may stay awake until the idle timer fires. Wait a few seconds after waking before closing the lid again.

---

## COSMIC Notes (Fedora COSMIC)
- **Lock state**: COSMIC's lock screen (`cosmic-greeter`) doesn't set logind's `LockedHint`; it creates `$XDG_RUNTIME_DIR/cosmic-greeter-<session>.lock` while locked. `lock-sleep` and `sleep-notify` use that file, and find the session with `loginctl show-user`.
- **Idle time**: COSMIC has no D-Bus idle API, only Wayland's `ext-idle-notify-v1`. `lock-sleep` runs `swayidle` to keep an idle flag, so typing your password resets the 30-second countdown, and a wake nobody touches still sleeps again after 30 seconds. Without `swayidle` (or if it keeps exiting) it counts from the lock/resume instead, and picks `swayidle` up once it is installed.
- **COSMIC Settings → Power** timers (screen off, automatic suspend on battery/AC) still apply. Their suspend also goes through suspend-then-hibernate.
- **Docked**: with an external monitor connected, COSMIC blocks the lid switch, so closing the lid keeps the laptop awake (logind's `HandleLidSwitchDocked=ignore`). Unplugging the monitor with the lid closed suspends it.
- **On AC**: while suspended on the charger, systemd briefly wakes once per hibernate delay to re-check the power source, then suspends again.

---

## Important Rules for Dual-Boot (Windows 11)
- Turn off **Fast Startup** in Windows Control Panel.
- **Never boot into Windows while Linux is hibernated** if you share data partitions (e.g. NTFS), as this can corrupt filesystem caches. Always resume Linux first before booting into Windows.
