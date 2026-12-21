#!/bin/sh
# Transactional owner for the Kindle MediaTek Bluetooth controller.
#
# The Bluetooth engine is a separate ARM executable. It must implement:
#   --preflight
#   --transport file:/dev/stpbt --ready-file PATH --status-file PATH
# and create READY_FILE only after HCI reset + controller initialization.
#
# This supervisor deliberately refuses to touch Amazon services until that
# engine is installed and its preflight succeeds.

set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "$SELF_DIR" in */scripts|*/bin) BASE_DIR=$(CDPATH= cd -- "$SELF_DIR/.." && pwd) ;; *) BASE_DIR=$SELF_DIR ;; esac
ENGINE=${BTA_ENGINE:-$BASE_DIR/bin/bta-engine}
GST_WRAPPER=${BTA_GST_WRAPPER:-$BASE_DIR/bin/gst-launch-1.0}
GST_CMD=$(command -v gst-launch-1.0 2>/dev/null || :)
GST_PATH=${BTA_GST_PATH:-$(readlink -f "$GST_CMD" 2>/dev/null || echo "$GST_CMD")}
DEVICE=${BTA_DEVICE:-/dev/stpbt}
RUN_DIR=${BTA_RUN_DIR:-/mnt/us/btaudio/run}
GST_BACKUP=${BTA_GST_BACKUP:-/mnt/us/btaudio/gst-launch-1.0.original}
PROC_MOUNTS=${BTA_PROC_MOUNTS:-/proc/mounts}
PROC_ROOT=${BTA_PROC_ROOT:-/proc}
INITCTL=${BTA_INITCTL:-/sbin/initctl}
LOCK_DIR=$RUN_DIR/supervisor.lock
STATE=$RUN_DIR/takeover.state
LOG=$RUN_DIR/supervisor.log
READY=$RUN_DIR/engine.ready
STATUS=$RUN_DIR/engine.status
ENGINE_PID_FILE=$RUN_DIR/engine.pid
RECOVERY_SCRIPT=${BTA_RECOVERY_SCRIPT:-/mnt/us/btaudio/recover.sh}
ENGINE_SCRIPT=$BASE_DIR/bin/engine/main.py
SBC_PROFILE_FILE=${BTA_SBC_PROFILE_FILE:-/mnt/us/btaudio/sbc-profile}
SBC_PROFILE=${BTA_SBC_PROFILE:-}
if [ -z "$SBC_PROFILE" ] && [ -r "$SBC_PROFILE_FILE" ]; then
    SBC_PROFILE=$(tr -d '\r\n ' < "$SBC_PROFILE_FILE")
fi
SBC_PROFILE=${SBC_PROFILE:-default}
WAIT_SECS=${BTA_WAIT_SECS:-35}

say() {
    printf '%s\n' "$*"
    mkdir -p "$RUN_DIR" 2>/dev/null || :
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo time)" "$*" >> "$LOG" 2>/dev/null || :
}

fail() {
    say "ERROR: $*"
    return 1
}

is_root() {
    [ "${BTA_TEST_MODE:-0}" = 1 ] || [ "$(id -u)" = 0 ]
}

job_running() {
    "$INITCTL" status "$1" 2>/dev/null | grep -q 'start/running'
}

wait_job_stopped() {
    service=$1
    n=0
    while [ "$n" -lt 5 ]; do
        if ! job_running "$service"; then return 0; fi
        sleep 1
        n=$((n + 1))
    done
    return 1
}

wait_job_running() {
    service=$1
    n=0
    while [ "$n" -lt 10 ]; do
        if job_running "$service"; then return 0; fi
        sleep 1
        n=$((n + 1))
    done
    return 1
}

job_stop() {
    "$INITCTL" stop "$1" >/dev/null 2>&1
}

job_start() {
    "$INITCTL" start "$1" >/dev/null 2>&1
}

read_state() {
    key=$1
    [ -r "$STATE" ] || return 1
    sed -n "s/^$key=//p" "$STATE" | head -n 1
}

write_state() {
    tmp=$STATE.tmp
    {
        printf 'phase=%s\n' "$1"
        printf 'btmanagerd=%s\n' "$2"
        printf 'acsbtfd=%s\n' "$3"
        printf 'engine_pid=%s\n' "$4"
        printf 'gst_path=%s\n' "$5"
        printf 'gst_backup=%s\n' "$6"
        printf 'engine_script=%s\n' "$ENGINE_SCRIPT"
    } > "$tmp" || return 1
    chmod 600 "$tmp" 2>/dev/null || :
    mv -f "$tmp" "$STATE"
}

engine_is_ours() {
    pid=$1
    [ -n "$pid" ] || return 1
    [ -r "$PROC_ROOT/$pid/cmdline" ] || return 1
    cmdline=$(tr '\000' ' ' < "$PROC_ROOT/$pid/cmdline" 2>/dev/null || :)
    printf '%s' "$cmdline" | grep -Fq "$ENGINE" && return 0
    recorded_script=$(read_state engine_script 2>/dev/null || :)
    [ -n "$recorded_script" ] && printf '%s' "$cmdline" | grep -Fq "$recorded_script" && return 0
    printf '%s' "$cmdline" | grep -Fq "$BASE_DIR/bin/engine/main.py" && return 0
    # Retain compatibility with an older Nuitka experimental bundle.
    printf '%s' "$cmdline" | grep -Fq "$BASE_DIR/bin/engine.dist/main.bin"
}

stop_engine() {
    pid=$1
    [ -n "$pid" ] || return 0
    if ! kill -0 "$pid" 2>/dev/null; then
        say "Recorded engine PID $pid is already stopped"
        rm -f "$ENGINE_PID_FILE" "$READY"
        return 0
    fi
    if ! engine_is_ours "$pid"; then
        say "Refusing to signal PID $pid: it is not the recorded Bluetooth engine"
        return 1
    fi
    kill -TERM "$pid" 2>/dev/null || :
    n=0
    while [ "$n" -lt 5 ]; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
        n=$((n + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        if engine_is_ours "$pid"; then
            say "Engine did not exit after TERM; sending KILL to recorded engine PID $pid"
            kill -KILL "$pid" 2>/dev/null || :
            n=0
            while [ "$n" -lt 3 ] && kill -0 "$pid" 2>/dev/null; do
                sleep 1
                n=$((n + 1))
            done
            if kill -0 "$pid" 2>/dev/null; then
                say "ERROR: recorded engine PID $pid is still alive after KILL"
                return 1
            fi
        else
            say "PID $pid changed identity during shutdown; not signalling again"
            return 1
        fi
    fi
    rm -f "$ENGINE_PID_FILE" "$READY"
    return 0
}

gst_is_mounted() {
    target=$1
    [ -r "$PROC_MOUNTS" ] || return 1
    awk -v target="$target" '$2 == target { found=1 } END { exit !found }' "$PROC_MOUNTS"
}

restore_gst() {
    gst_path=$1
    gst_backup=$2
    [ -n "$gst_path" ] || return 0
    if gst_is_mounted "$gst_path"; then
        say "Removing temporary GStreamer bind mount"
        umount "$gst_path" || {
            say "ERROR: failed to unmount GStreamer wrapper at $gst_path"
            return 1
        }
    fi
    if [ -f "$gst_backup" ]; then
        if ! cmp -s "$gst_path" "$gst_backup"; then
            say "ERROR: underlying GStreamer launcher differs from its verified backup; leaving backup in place"
            return 1
        fi
        rm -f "$gst_backup"
        say "Original GStreamer launcher is visible and verified"
    else
        say "WARNING: no GStreamer backup found at $gst_backup"
    fi
}

install_gst_wrapper() {
    gst_path=$1
    [ -x "$GST_WRAPPER" ] || { fail "GStreamer FIFO wrapper missing: $GST_WRAPPER"; return 1; }
    [ -f "$GST_BACKUP" ] && cmp -s "$gst_path" "$GST_BACKUP" || {
        fail "original GStreamer launcher backup is missing or does not match $gst_path"
        return 1
    }
    gst_is_mounted "$gst_path" && {
        fail "GStreamer launcher is already a mount point"
        return 1
    }
    mount --bind "$GST_WRAPPER" "$gst_path" || {
        fail "could not bind-mount the GStreamer wrapper over $gst_path"
        return 1
    }
    gst_is_mounted "$gst_path" || {
        umount "$gst_path" 2>/dev/null || :
        fail "GStreamer wrapper bind mount was not visible in $PROC_MOUNTS"
        return 1
    }
    say "GStreamer mixersink now routes through a temporary bind mount; /usr remains unchanged"
}

restore_stock() {
    btmanagerd=$1
    acsbtfd=$2

    # Restore dependency order. Only restart jobs that were running before
    # takeover; never turn on a service that the user had already stopped.
    if [ "$btmanagerd" = 1 ] && ! job_running btmanagerd; then
        say "Restoring btmanagerd"
        if job_start btmanagerd; then
            wait_job_running btmanagerd || say "WARNING: btmanagerd did not reach running state"
        else
            say "WARNING: could not restart btmanagerd"
        fi
    fi
    if [ "$acsbtfd" = 1 ] && ! job_running acsbtfd; then
        say "Restoring acsbtfd"
        if job_start acsbtfd; then
            wait_job_running acsbtfd || say "WARNING: acsbtfd did not reach running state"
        else
            say "WARNING: could not restart acsbtfd"
        fi
    fi
}

restore_native_stack() {
    # If both stock jobs are down, a remaining /dev/stpbt holder is an
    # untracked engine/owner. Do not create a controller ownership conflict.
    if ! job_running btmanagerd && ! job_running acsbtfd; then
        if holders_of_device; then
            say "ERROR: controller has an untracked owner; refusing to start native Bluetooth services"
            return 1
        fi
    fi
    # Respect the dependency: acsbtfd must not be started unless btmanagerd
    # has reached start/running. Explicit restore still forces both services.
    if ! job_running btmanagerd; then
        say "Starting native Bluetooth service: btmanagerd"
        job_start btmanagerd || {
            say "ERROR: initctl could not start btmanagerd"
            return 1
        }
        wait_job_running btmanagerd || {
            say "ERROR: btmanagerd did not reach start/running"
            return 1
        }
    else
        say "btmanagerd is already running"
    fi
    if ! job_running acsbtfd; then
        say "Starting native Bluetooth service: acsbtfd"
        job_start acsbtfd || {
            say "ERROR: initctl could not start acsbtfd"
            return 1
        }
        wait_job_running acsbtfd || {
            say "ERROR: acsbtfd did not reach start/running"
            return 1
        }
    else
        say "acsbtfd is already running"
    fi
    return 0
}

holders_of_device() {
    found=0
    for fd in "$PROC_ROOT"/*/fd/*; do
        [ -e "$fd" ] || [ -L "$fd" ] || continue
        target=$(readlink "$fd" 2>/dev/null || :)
        if [ "$target" = "$DEVICE" ]; then
            pid=$(printf '%s\n' "$fd" | cut -d/ -f3)
            comm=$(cat "$PROC_ROOT/$pid/comm" 2>/dev/null || echo unknown)
            say "Controller still held: PID $pid ($comm)"
            found=1
        fi
    done
    if [ "$found" = 1 ]; then return 0; else return 1; fi
}

install_recovery_copy() {
    recovery_dir=$(dirname "$RECOVERY_SCRIPT")
    mkdir -p "$recovery_dir" || {
        fail "could not create persistent recovery directory: $recovery_dir"
        return 1
    }
    recovery_tmp=$RECOVERY_SCRIPT.new
    cp "$SELF_DIR/bta-supervisor.sh" "$recovery_tmp" &&
        chmod 700 "$recovery_tmp" &&
        mv -f "$recovery_tmp" "$RECOVERY_SCRIPT" || {
            rm -f "$recovery_tmp"
            fail "could not install standalone recovery script: $RECOVERY_SCRIPT"
            return 1
        }
    say "Persistent recovery script installed at $RECOVERY_SCRIPT"
}

preflight() {
    is_root || { fail "must run as root"; return 1; }
    [ -c "$DEVICE" ] || { fail "$DEVICE is not a character device"; return 1; }
    [ -x "$INITCTL" ] || { fail "initctl not executable at $INITCTL"; return 1; }
    [ -x "$ENGINE" ] || { fail "Bluetooth engine missing: $ENGINE"; return 1; }
    [ -x "$GST_WRAPPER" ] || { fail "GStreamer FIFO wrapper missing: $GST_WRAPPER"; return 1; }
    [ -n "$GST_PATH" ] && [ -x "$GST_PATH" ] || { fail "gst-launch-1.0 executable not found"; return 1; }
    command -v mount >/dev/null 2>&1 && command -v umount >/dev/null 2>&1 || {
        fail "mount and umount commands are required for the temporary GStreamer bind mount"
        return 1
    }
    backup_dir=$(dirname "$GST_BACKUP")
    mkdir -p "$backup_dir" 2>/dev/null || { fail "cannot create writable GStreamer backup directory: $backup_dir"; return 1; }
    [ -w "$backup_dir" ] || { fail "GStreamer backup directory is not writable: $backup_dir"; return 1; }
    [ -n "$GST_BACKUP" ] && [ ! -e "$GST_BACKUP" ] || { fail "stale GStreamer backup exists; run emergency recovery first"; return 1; }
    "$ENGINE" --preflight >> "$LOG" 2>&1 || {
        fail "Bluetooth engine preflight failed; stock services left untouched"
        return 1
    }
    say "Preflight passed; no stock service or controller state changed"
}

acquire_lock() {
    mkdir -p "$RUN_DIR" || return 1
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        fail "another supervisor operation holds $LOCK_DIR"
        return 1
    fi
    trap 'rmdir "$LOCK_DIR" 2>/dev/null || :' EXIT HUP INT TERM
}

do_start() {
    acquire_lock || return 1
    if [ -f "$STATE" ] && [ "$(read_state phase)" = active ]; then
        say "Takeover already marked active; refusing duplicate start"
        return 1
    fi
    preflight || return 1
    install_recovery_copy || return 1

    bt_was=0
    acs_was=0
    job_running btmanagerd && bt_was=1
    job_running acsbtfd && acs_was=1

    rm -f "$READY" "$STATUS"
    write_state starting "$bt_was" "$acs_was" "" "$GST_PATH" "$GST_BACKUP" || {
        fail "could not persist rollback state"
        return 1
    }
    cp -p "$GST_PATH" "$GST_BACKUP" && cmp -s "$GST_PATH" "$GST_BACKUP" || {
        rm -f "$GST_BACKUP" "$STATE"
        fail "could not create and verify writable backup of $GST_PATH at $GST_BACKUP"
        return 1
    }

    # acsbtfd depends on btmanagerd. Stop the dependent service first.
    if [ "$acs_was" = 1 ]; then
        say "Stopping acsbtfd"
        job_stop acsbtfd && wait_job_stopped acsbtfd || {
            restore_gst "$GST_PATH" "$GST_BACKUP" || :
            restore_stock "$bt_was" "$acs_was"
            rm -f "$STATE"
            fail "could not stop acsbtfd"
            return 1
        }
    fi
    if [ "$bt_was" = 1 ]; then
        say "Stopping btmanagerd"
        job_stop btmanagerd && wait_job_stopped btmanagerd || {
            restore_gst "$GST_PATH" "$GST_BACKUP" || :
            restore_stock "$bt_was" "$acs_was"
            rm -f "$STATE"
            fail "could not stop btmanagerd"
            return 1
        }
    fi

    n=0
    while [ "$n" -lt 5 ]; do
        holders_of_device || break
        sleep 1
        n=$((n + 1))
    done
    if holders_of_device; then
        restore_gst "$GST_PATH" "$GST_BACKUP" || :
        restore_stock "$bt_was" "$acs_was"
        rm -f "$STATE"
        fail "controller remains owned by another process; takeover aborted"
        return 1
    fi

    say "Launching isolated A2DP engine"
    "$ENGINE" --transport "file:$DEVICE" --ready-file "$READY" --status-file "$STATUS" \
        --sbc-profile "$SBC_PROFILE" >> "$LOG" 2>&1 &
    engine_pid=$!
    printf '%s\n' "$engine_pid" > "$ENGINE_PID_FILE"
    if ! write_state starting "$bt_was" "$acs_was" "$engine_pid" "$GST_PATH" "$GST_BACKUP"; then
        stop_engine "$engine_pid" || :
        restore_gst "$GST_PATH" "$GST_BACKUP" || :
        restore_stock "$bt_was" "$acs_was"
        rm -f "$STATE"
        fail "could not persist engine PID rollback state"
        return 1
    fi

    n=0
    while [ "$n" -lt "$WAIT_SECS" ]; do
        if [ -f "$READY" ] && kill -0 "$engine_pid" 2>/dev/null; then
            if ! install_gst_wrapper "$GST_PATH"; then
                stop_engine "$engine_pid" || :
                restore_gst "$GST_PATH" "$GST_BACKUP" || :
                restore_stock "$bt_was" "$acs_was"
                rm -f "$STATE"
                return 1
            fi
            if ! write_state active "$bt_was" "$acs_was" "$engine_pid" "$GST_PATH" "$GST_BACKUP"; then
                stop_engine "$engine_pid" || :
                restore_gst "$GST_PATH" "$GST_BACKUP" || :
                restore_stock "$bt_was" "$acs_was"
                rm -f "$STATE"
                fail "could not persist active takeover state"
                return 1
            fi
            say "Bluetooth engine and GStreamer route are active"
            return 0
        fi
        if ! kill -0 "$engine_pid" 2>/dev/null; then
            break
        fi
        sleep 1
        n=$((n + 1))
    done

    say "Engine failed to become ready; rolling back"
    stop_engine "$engine_pid" || :
    restore_gst "$GST_PATH" "$GST_BACKUP" || :
    restore_stock "$bt_was" "$acs_was"
    rm -f "$STATE"
    fail "A2DP engine did not reach ready state"
    return 1
}

do_stop() {
    acquire_lock || return 1
    [ -f "$STATE" ] || {
        say "No takeover state recorded; nothing to stop"
        return 0
    }
    bt_was=$(read_state btmanagerd)
    acs_was=$(read_state acsbtfd)
    pid=$(read_state engine_pid)
    gst_path=$(read_state gst_path)
    gst_backup=$(read_state gst_backup)
    [ -n "$gst_path" ] || gst_path=$GST_PATH
    [ -n "$gst_backup" ] || gst_backup=$GST_BACKUP
    stop_engine "$pid" || {
        fail "engine could not be safely stopped; leaving takeover state intact and not starting native services"
        return 1
    }
    restore_ok=1
    restore_gst "$gst_path" "$gst_backup" || restore_ok=0
    restore_stock "$bt_was" "$acs_was"
    if [ "$restore_ok" = 1 ]; then
        rm -f "$STATE" "$READY" "$STATUS" "$ENGINE_PID_FILE"
        say "Takeover stopped; original Bluetooth service state restored"
    else
        say "ERROR: recovery state retained because the GStreamer bind mount could not be safely removed"
        return 1
    fi
}

do_recover() {
    # Emergency recovery is stronger than normal stop: ensure native stack.
    acquire_lock || return 1
    if [ ! -f "$STATE" ]; then
        if [ -n "$GST_PATH" ] && { [ -f "$GST_BACKUP" ] || gst_is_mounted "$GST_PATH"; }; then
            restore_gst "$GST_PATH" "$GST_BACKUP" || return 1
            say "Recovered orphaned GStreamer launcher backup"
        else
            say "No takeover state recorded; checking native Bluetooth services"
        fi
        restore_native_stack || return 1
        say "Native Bluetooth stack is running"
        return 0
    fi
    bt_was=$(read_state btmanagerd)
    acs_was=$(read_state acsbtfd)
    pid=$(read_state engine_pid)
    gst_path=$(read_state gst_path)
    gst_backup=$(read_state gst_backup)
    [ -n "$gst_path" ] || gst_path=$GST_PATH
    [ -n "$gst_backup" ] || gst_backup=$GST_BACKUP
    if [ -n "$pid" ]; then
        stop_engine "$pid" || {
            fail "engine PID could not be safely stopped; refusing to start native services beside it"
            return 1
        }
    fi
    restore_ok=1
    restore_gst "$gst_path" "$gst_backup" || restore_ok=0
    restore_native_stack || restore_ok=0
    if [ "$restore_ok" = 1 ]; then
        rm -f "$STATE" "$READY" "$STATUS" "$ENGINE_PID_FILE"
        say "Recovery completed; native Bluetooth stack is running"
    else
        say "ERROR: recovery incomplete; state retained for another attempt"
        return 1
    fi
}

do_restore() {
    # Explicit Restore always brings back the Kindle-native stack, even when
    # a previous crash removed or corrupted takeover.state.
    acquire_lock || return 1
    if [ -f "$STATE" ]; then
        pid=$(read_state engine_pid)
        gst_path=$(read_state gst_path)
        gst_backup=$(read_state gst_backup)
        if [ -n "$pid" ]; then
            stop_engine "$pid" || {
                fail "could not safely stop the recorded engine; native services not started"
                return 1
            }
        fi
    else
        gst_path=$GST_PATH
        gst_backup=$GST_BACKUP
        say "No takeover state file; performing best-effort native-stack restore"
    fi
    restore_gst "$gst_path" "$gst_backup" || return 1
    restore_native_stack || {
        fail "one or more native Bluetooth services failed to start"
        return 1
    }
    rm -f "$STATE" "$READY" "$STATUS" "$ENGINE_PID_FILE"
    say "Restore complete: btmanagerd and acsbtfd are running"
}

do_status() {
    printf 'device=%s\n' "$DEVICE"
    printf 'engine=%s\n' "$ENGINE"
    printf 'gst_wrapper=%s\n' "$GST_WRAPPER"
    printf 'gst_launcher=%s\n' "$GST_PATH"
    printf 'state=%s\n' "$(read_state phase 2>/dev/null || echo inactive)"
    printf 'btmanagerd=%s\n' "$("$INITCTL" status btmanagerd 2>/dev/null || echo unavailable)"
    printf 'acsbtfd=%s\n' "$("$INITCTL" status acsbtfd 2>/dev/null || echo unavailable)"
    if [ -f "$ENGINE_PID_FILE" ]; then
        printf 'engine_pid=%s\n' "$(cat "$ENGINE_PID_FILE")"
    fi
    holders_of_device || :
}

case "${1:-status}" in
    preflight) preflight ;;
    start) do_start ;;
    stop) do_stop ;;
    restore) do_restore ;;
    recover) do_recover ;;
    status) do_status ;;
    *)
        echo "usage: $0 {status|preflight|start|stop|restore|recover}" >&2
        exit 2
        ;;
esac
