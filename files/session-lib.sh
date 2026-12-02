# Shared helpers for lock-sleep and sleep-notify: lock state, idle state and
# session checks for GNOME and COSMIC. Sourced, not executed.
# Installed to /usr/local/lib/suspend-then-hibernate/session-lib.sh.

# Desktop backend, chosen at runtime (the user units are enabled globally).
case ":${XDG_CURRENT_DESKTOP:-}:" in
    *:COSMIC:*) DESKTOP=cosmic ;;
    *:GNOME:*)  DESKTOP=gnome ;;
    *)
        # XDG_CURRENT_DESKTOP missing from the user manager's environment:
        # probe the running desktop instead of giving up.
        if gdbus call --session --dest org.gnome.ScreenSaver \
                --object-path /org/gnome/ScreenSaver \
                --method org.gnome.ScreenSaver.GetActive >/dev/null 2>&1; then
            DESKTOP=gnome
        elif pgrep -u "$UID" -x cosmic-comp >/dev/null 2>&1; then
            DESKTOP=cosmic
        else
            DESKTOP=unknown
        fi
        ;;
esac

# logind session of this user's graphical login. systemd --user services don't
# get XDG_SESSION_ID, so ask logind for the user's display session.
session_id() {
    [ -n "${XDG_SESSION_ID:-}" ] && { echo "$XDG_SESSION_ID"; return; }
    loginctl show-user "$UID" -p Display --value 2>/dev/null
}

# True if this session is the one in front of the user (not switched away).
session_active() {
    local sid
    sid=$(session_id)
    [ -n "$sid" ] || return 0
    [ "$(loginctl show-session "$sid" -p Active --value 2>/dev/null)" = yes ]
}

is_locked() {
    case $DESKTOP in
        gnome)
            gdbus call --session --dest org.gnome.ScreenSaver \
                --object-path /org/gnome/ScreenSaver \
                --method org.gnome.ScreenSaver.GetActive 2>/dev/null | grep -q true
            ;;
        cosmic)
            # cosmic-greeter creates this file when it locks the session and
            # removes it on unlock. It doesn't set logind's LockedHint.
            local sid
            sid=$(session_id)
            [ -n "$sid" ] && [ -e "${XDG_RUNTIME_DIR:-/run/user/$UID}/cosmic-greeter-$sid.lock" ]
            ;;
        *)
            return 1
            ;;
    esac
}

on_battery() {
    # Needs a battery (desktops have none), and no mains adapter online.
    grep -qx Battery /sys/class/power_supply/*/type 2>/dev/null &&
        ! grep -qx 1 /sys/class/power_supply/*/online 2>/dev/null
}

# --- Idle detection -----------------------------------------------------------
# GNOME: Mutter's IdleMonitor over D-Bus.
# COSMIC: no D-Bus idle API; the compositor only offers Wayland's
# ext-idle-notify-v1. swayidle speaks it and keeps a flag file that exists while
# the user has been idle for IDLE_SECS. The compositor sends no "resumed" event
# on wake without input, so the flag also survives a wake nobody touched.

IDLE_FLAG="${XDG_RUNTIME_DIR:-/run/user/$UID}/lock-sleep.idle"
IDLE_PID=
IDLE_FAILS=0
IDLE_WARNED=

idle_start() {   # idle_start SECONDS
    IDLE_SECS=$1
    [ "$DESKTOP" = cosmic ] || return 0
    rm -f "$IDLE_FLAG"
    if ! command -v swayidle >/dev/null 2>&1; then
        [ -n "$IDLE_WARNED" ] || echo "lock-sleep: swayidle not found; on COSMIC idle time" \
            "can't be measured, so the lock delay counts from lock/resume only." >&2
        IDLE_WARNED=1
        return 0
    fi
    local q
    printf -v q %q "$IDLE_FLAG"
    swayidle timeout "$IDLE_SECS" "touch $q" resume "rm -f $q" &
    IDLE_PID=$!
}

idle_stop() {
    [ -n "$IDLE_PID" ] && kill "$IDLE_PID" 2>/dev/null
    IDLE_PID=
    rm -f "$IDLE_FLAG"
}

# Called every poll: restart swayidle if it died (e.g. compositor restart), give
# up after 3 quick failures (falls back to the lock/resume timer), and pick it
# up if it gets installed while we run.
idle_check() {
    [ "$DESKTOP" = cosmic ] || return 0
    if [ -z "$IDLE_PID" ]; then
        (( IDLE_FAILS < 3 )) && command -v swayidle >/dev/null 2>&1 && idle_start "$IDLE_SECS"
        return 0
    fi
    kill -0 "$IDLE_PID" 2>/dev/null && { IDLE_FAILS=0; return 0; }
    IDLE_PID=
    rm -f "$IDLE_FLAG"
    if (( ++IDLE_FAILS >= 3 )); then
        echo "lock-sleep: swayidle keeps exiting; counting from lock/resume only" >&2
        return 0
    fi
    echo "lock-sleep: swayidle exited, restarting it" >&2
    idle_start "$IDLE_SECS"
}

# True if the user has been idle for at least IDLE_SECS.
is_idle() {
    case $DESKTOP in
        gnome)
            local ms
            ms=$(gdbus call --session --dest org.gnome.Mutter.IdleMonitor \
                    --object-path /org/gnome/Mutter/IdleMonitor/Core \
                    --method org.gnome.Mutter.IdleMonitor.GetIdletime 2>/dev/null |
                 grep -oE '[0-9]+' | tail -1)
            (( ${ms:-0} >= IDLE_SECS * 1000 ))
            ;;
        cosmic)
            # Without swayidle, fall back to "idle" so only the lock/resume
            # timer applies.
            [ -z "$IDLE_PID" ] || [ -e "$IDLE_FLAG" ]
            ;;
        *)
            return 1
            ;;
    esac
}
