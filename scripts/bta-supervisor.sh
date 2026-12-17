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
DEVICE=${BTA_DEVICE:-/dev/stpbt}
RUN_DIR=${BTA_RUN_DIR:-/mnt/us/btaudio/run}
PROC_ROOT=${BTA_PROC_ROOT:-/proc}
INITCTL=${BTA_INITCTL:-/sbin/initctl}
LOCK_DIR=$RUN_DIR/supervisor.lock
STATE=$RUN_DIR/takeover.state
LOG=$RUN_DIR/supervisor.log
READY=$RUN_DIR/engine.ready
STATUS=$RUN_DIR/engine.status
ENGINE_PID_FILE=$RUN_DIR/engine.pid
WAIT_SECS=${BTA_WAIT_SECS:-15}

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
    } > "$tmp" || return 1
    chmod 600 "$tmp" 2>/dev/null || :
    mv -f "$tmp" "$STATE"
}

engine_is_ours() {
    pid=$1
    [ -n "$pid" ] || return 1
    [ -r "$PROC_ROOT/$pid/cmdline" ] || return 1
    tr '\000' ' ' < "$PROC_ROOT/$pid/cmdline" 2>/dev/null | grep -Fq "$ENGINE"
}

stop_engine() {
    pid=$1
    [ -n "$pid" ] || return 0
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
            kill -KILL "$pid" 2>/dev/null || :
        else
            say "PID $pid changed identity during shutdown; not signalling again"
            return 1
        fi
    fi
    rm -f "$ENGINE_PID_FILE" "$READY"
    return 0
}

restore_stock() {
    btmanagerd=$1
    acsbtfd=$2

    # Restore dependency order. Only restart jobs that were running before
    # takeover; never turn on a service that the user had already stopped.
    if [ "$btmanagerd" = 1 ] && ! job_running btmanagerd; then
        say "Restoring btmanagerd"
        job_start btmanagerd || say "WARNING: could not restart btmanagerd"
    fi
    if [ "$acsbtfd" = 1 ] && ! job_running acsbtfd; then
        say "Restoring acsbtfd"
        job_start acsbtfd || say "WARNING: could not restart acsbtfd"
    fi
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

preflight() {
    is_root || { fail "must run as root"; return 1; }
    [ -c "$DEVICE" ] || { fail "$DEVICE is not a character device"; return 1; }
    [ -x "$INITCTL" ] || { fail "initctl not executable at $INITCTL"; return 1; }
    [ -x "$ENGINE" ] || { fail "Bluetooth engine missing: $ENGINE"; return 1; }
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
    preflight || return 1

    if [ -f "$STATE" ] && [ "$(read_state phase)" = active ]; then
        say "Takeover already marked active; refusing duplicate start"
        return 1
    fi

    bt_was=0
    acs_was=0
    job_running btmanagerd && bt_was=1
    job_running acsbtfd && acs_was=1

    rm -f "$READY" "$STATUS"
    write_state starting "$bt_was" "$acs_was" "" || {
        fail "could not persist rollback state"
        return 1
    }

    # acsbtfd depends on btmanagerd. Stop the dependent service first.
    if [ "$acs_was" = 1 ]; then
        say "Stopping acsbtfd"
        job_stop acsbtfd || {
            restore_stock "$bt_was" "$acs_was"
            rm -f "$STATE"
            fail "could not stop acsbtfd"
            return 1
        }
    fi
    if [ "$bt_was" = 1 ]; then
        say "Stopping btmanagerd"
        job_stop btmanagerd || {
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
        restore_stock "$bt_was" "$acs_was"
        rm -f "$STATE"
        fail "controller remains owned by another process; takeover aborted"
        return 1
    fi

    say "Launching isolated A2DP engine"
    "$ENGINE" --transport "file:$DEVICE" --ready-file "$READY" --status-file "$STATUS" \
        >> "$LOG" 2>&1 &
    engine_pid=$!
    printf '%s\n' "$engine_pid" > "$ENGINE_PID_FILE"
    write_state starting "$bt_was" "$acs_was" "$engine_pid"

    n=0
    while [ "$n" -lt "$WAIT_SECS" ]; do
        if [ -f "$READY" ] && kill -0 "$engine_pid" 2>/dev/null; then
            write_state active "$bt_was" "$acs_was" "$engine_pid"
            say "Bluetooth engine reports ready; takeover active"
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
    stop_engine "$pid" || return 1
    restore_stock "$bt_was" "$acs_was"
    rm -f "$STATE" "$READY" "$STATUS" "$ENGINE_PID_FILE"
    say "Takeover stopped; original Bluetooth service state restored"
}

do_recover() {
    # Recovery does not require the engine binary or plugin. It uses only the
    # recorded PID and original service state.
    acquire_lock || return 1
    [ -f "$STATE" ] || {
        say "No takeover state recorded; nothing to recover"
        return 0
    }
    bt_was=$(read_state btmanagerd)
    acs_was=$(read_state acsbtfd)
    pid=$(read_state engine_pid)
    if [ -n "$pid" ]; then
        stop_engine "$pid" || say "WARNING: engine PID could not be safely stopped"
    fi
    restore_stock "$bt_was" "$acs_was"
    rm -f "$STATE" "$READY" "$STATUS" "$ENGINE_PID_FILE"
    say "Recovery completed"
}

do_status() {
    printf 'device=%s\n' "$DEVICE"
    printf 'engine=%s\n' "$ENGINE"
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
    recover) do_recover ;;
    status) do_status ;;
    *)
        echo "usage: $0 {status|preflight|start|stop|recover}" >&2
        exit 2
        ;;
esac
