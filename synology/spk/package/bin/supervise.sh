#!/bin/sh
set -u

PKG_VAR="${PKG_VAR:-/var/packages/rustdesk-server/var}"
PKG_BIN="${PKG_BIN:-$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)}"
CONF="${PKG_VAR}/rustdesk-server.conf"
LOG_DIR="${PKG_VAR}/log"
SUPERVISE_LOG="${LOG_DIR}/supervise.log"

HBBS_PID=""
HBBR_PID=""

log_line() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "${SUPERVISE_LOG}"
}

load_conf() {
    [ -f "${CONF}" ] || return 0
    line=""
    while IFS= read -r line || [ -n "${line:-}" ]; do
        case "${line}" in
            ''|\#*) continue ;;
        esac
        key=$(printf '%s' "${line}" | cut -d= -f1 | tr -d ' \t\r')
        value=$(printf '%s' "${line}" | cut -d= -f2- | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/\r$//')
        case "${key}" in
            HBBS_PORT|HBBR_PORT|BIND|RELAY_SERVERS|ENCRYPTED_ONLY|KEY|ALWAYS_USE_RELAY|RUST_LOG|DB_URL|TEST_HBBS|SINGLE_BANDWIDTH|TOTAL_BANDWIDTH|LIMIT_SPEED|DOWNGRADE_THRESHOLD|DOWNGRADE_START_CHECK|MAX_DATABASE_CONNECTIONS|MAX_MESSAGE_KB)
                export "${key}=${value}"
                ;;
        esac
    done < "${CONF}"
}

valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

start_hbbs() {
    set -- -p "${HBBS_PORT}"
    [ -n "${BIND:-}" ] && set -- "$@" -b "${BIND}"
    [ -n "${RELAY_SERVERS:-}" ] && set -- "$@" -r "${RELAY_SERVERS}"
    if [ "${ENCRYPTED_ONLY:-0}" = "1" ] || [ -n "${KEY:-}" ]; then
        if [ -n "${KEY:-}" ]; then
            set -- "$@" -k "${KEY}"
        else
            set -- "$@" -k "_"
        fi
    fi
    "${PKG_BIN}/hbbs" "$@" >> "${LOG_DIR}/hbbs.log" 2>&1 &
    HBBS_PID=$!
    log_line "started hbbs (pid ${HBBS_PID})"
}

start_hbbr() {
    set -- -p "${HBBR_PORT}"
    [ -n "${BIND:-}" ] && set -- "$@" -b "${BIND}"
    if [ "${ENCRYPTED_ONLY:-0}" = "1" ] || [ -n "${KEY:-}" ]; then
        if [ -n "${KEY:-}" ]; then
            set -- "$@" -k "${KEY}"
        else
            set -- "$@" -k "_"
        fi
    fi
    "${PKG_BIN}/hbbr" "$@" >> "${LOG_DIR}/hbbr.log" 2>&1 &
    HBBR_PID=$!
    log_line "started hbbr (pid ${HBBR_PID})"
}

cleanup() {
    trap - TERM INT HUP
    [ -n "${HBBS_PID}" ] && kill -TERM "${HBBS_PID}" 2>/dev/null || true
    [ -n "${HBBR_PID}" ] && kill -TERM "${HBBR_PID}" 2>/dev/null || true
    [ -n "${HBBS_PID}" ] && wait "${HBBS_PID}" 2>/dev/null || true
    [ -n "${HBBR_PID}" ] && wait "${HBBR_PID}" 2>/dev/null || true
    log_line "stopped"
    exit 0
}

trap cleanup TERM INT HUP

mkdir -p "${LOG_DIR}" "${PKG_VAR}/run" || exit 1
load_conf

HBBS_PORT="${HBBS_PORT:-21116}"
HBBR_PORT="${HBBR_PORT:-21117}"
RUST_LOG="${RUST_LOG:-info}"
ALWAYS_USE_RELAY="${ALWAYS_USE_RELAY:-N}"
DB_URL="${DB_URL:-${PKG_VAR}/db_v2.sqlite3}"

if ! valid_port "${HBBS_PORT}" || ! valid_port "${HBBR_PORT}"; then
    log_line "invalid HBBS_PORT or HBBR_PORT in ${CONF}"
    exit 1
fi

export RUST_LOG ALWAYS_USE_RELAY DB_URL

start_hbbs
start_hbbr

while :; do
    sleep 2
    if ! kill -0 "${HBBS_PID}" 2>/dev/null; then
        wait "${HBBS_PID}" 2>/dev/null || true
        log_line "hbbs exited, restarting"
        start_hbbs
    fi
    if ! kill -0 "${HBBR_PID}" 2>/dev/null; then
        wait "${HBBR_PID}" 2>/dev/null || true
        log_line "hbbr exited, restarting"
        start_hbbr
    fi
done
