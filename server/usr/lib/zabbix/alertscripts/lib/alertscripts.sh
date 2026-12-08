#!/bin/bash
#
# Общая часть для скриптов из /usr/lib/zabbix/alertscripts:
# reading alertscripts.conf, logging, async run with per-arguments lock.
#
# Подключается из обёрток:
#   . "$(dirname "$0")/lib/alertscripts.sh"
#   as_run_async <prefix> <script.pl> "$@"
#
# Формат конфига — простые строки KEY=value (см. /etc/zabbix/alertscripts.conf).
# Значение переменной окружения с тем же именем имеет приоритет над конфигом,
# поэтому токен можно не хранить в файле: ZABBIX_API_TOKEN=... manage_...sh ...
#

AS_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# Каталог скриптов по умолчанию; ключ конфига ALERTSCRIPTS_DIR его перекрывает
AS_SCRIPT_DIR="$(dirname -- "$AS_LIB_DIR")"

AS_CONF_PATH=""
declare -gA AS_CONF 2>/dev/null || true

# --- config -------------------------------------------------------------

as_find_conf() {
    [ -n "$AS_CONF_PATH" ] && return 0
    local candidate
    for candidate in \
        "${ALERTSCRIPTS_CONF:-}" \
        "/etc/zabbix/alertscripts.conf" \
        "$AS_SCRIPT_DIR/alertscripts.conf"; do
        if [ -n "$candidate" ] && [ -r "$candidate" ]; then
            AS_CONF_PATH="$candidate"
            return 0
        fi
    done
    echo "alertscripts: config not found; set ALERTSCRIPTS_CONF or create /etc/zabbix/alertscripts.conf" >&2
    return 1
}

as_load_conf() {
    as_find_conf || return 1
    local line key value
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *=*) ;; *) continue ;; esac
        key="${line%%=*}"
        value="${line#*=}"
        # trim surrounding whitespace
        key="${key#"${key%%[![:space:]]*}"}"; key="${key%"${key##*[![:space:]]}"}"
        value="${value#"${value%%[![:space:]]*}"}"; value="${value%"${value##*[![:space:]]}"}"
        # strip one level of quotes
        case "$value" in
            \"*\") value="${value#\"}"; value="${value%\"}" ;;
            \'*\') value="${value#\'}"; value="${value%\'}" ;;
        esac
        [ -n "$key" ] && AS_CONF["$key"]="$value"
    done < "$AS_CONF_PATH"
    return 0
}

# as_conf KEY [FALLBACK] — env, then config file, then FALLBACK.
# Без FALLBACK ключ обязателен: отсутствие = ошибка, а не тихая пустая строка.
as_conf() {
    local key="$1" fallback="${2-}" value
    value="${!key-}"
    if [ -z "$value" ] && [ -n "${AS_CONF[$key]-}" ]; then
        value="${AS_CONF[$key]}"
    fi
    if [ -z "$value" ]; then
        if [ $# -ge 2 ]; then
            printf '%s' "$fallback"
            return 0
        fi
        echo "alertscripts: required key '$key' is missing from ${AS_CONF_PATH:-config}" >&2
        return 1
    fi
    printf '%s' "$value"
    return 0
}

as_log() {
    printf '%s %s: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${1:-alertscripts}" "${*:2}" >&2
}

# --- async runner -------------------------------------------------------

# as_run_async PREFIX SCRIPT ARGS...
# Запускает SCRIPT (имя ищется в ALERTSCRIPTS_DIR) через setsid, не дожидаясь
# окончания. Одинаковые аргументы не запускаются параллельно: если процесс с
# таким набором аргументов ещё жив, запуск просто пропускается.
as_run_async() {
    local prefix="$1" script="$2"
    shift 2

    as_load_conf || return 1

    local script_path logdir rundir retention hash ts pidfile logfile lockfile script_dir
    script_dir="$(as_conf ALERTSCRIPTS_DIR "$AS_SCRIPT_DIR")" || return 1
    script_path="$script_dir/$script"
    [ -x "$script_path" ] || script_path="$script"

    if [ ! -x "$script_path" ]; then
        as_log "$prefix" "script '$script_path' not found or not executable"
        return 1
    fi

    logdir="$(as_conf ALERT_LOG_DIR /var/log/zabbix/externalscripts)" || return 1
    rundir="$(as_conf ALERT_RUN_DIR /tmp/alertscripts)" || return 1
    retention="$(as_conf ALERT_LOG_RETENTION 1)" || return 1

    mkdir -p -- "$logdir" "$rundir" 2>/dev/null

    # Lock на основе аргументов — одинаковые вызовы блокируются,
    # разные хосты/параметры работают параллельно
    hash="$(printf '%s' "${*:-noargs}" | md5sum | cut -d' ' -f1)"
    ts="$(date +%Y%m%d_%H%M%S)"
    pidfile="$rundir/${prefix}_${hash}.pid"
    lockfile="$rundir/${prefix}_${hash}.lock"
    logfile="$logdir/${prefix}_${ts}_${hash}.log"

    if [ -f "$pidfile" ]; then
        local old_pid
        old_pid="$(cat "$pidfile" 2>/dev/null)"
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            echo "$(date): Same args already running (PID $old_pid, hash $hash), skipping" \
                >> "$logdir/${prefix}_skipped.log"
            return 0
        fi
        # Процесс уже умер — чистим
        rm -f -- "$pidfile" "$lockfile"
    fi

    if command -v setsid >/dev/null 2>&1; then
        setsid "$script_path" "$@" > "$logfile" 2>&1 &
    else
        "$script_path" "$@" > "$logfile" 2>&1 &
    fi
    local child=$!
    echo "$child" > "$pidfile"
    disown "$child" 2>/dev/null || true

    # Очистка: логи старше ALERT_LOG_RETENTION дней и pid-файлы мёртвых процессов
    find "$logdir" -maxdepth 1 -name "${prefix}_*.log" -mtime "+$retention" -delete 2>/dev/null
    local stale
    for stale in "$rundir/${prefix}_"*.pid; do
        [ -e "$stale" ] || continue
        local pid
        pid="$(cat "$stale" 2>/dev/null)"
        [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || rm -f -- "$stale"
    done

    return 0
}
