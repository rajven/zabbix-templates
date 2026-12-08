#!/bin/bash

SCRIPT="/usr/lib/zabbix/alertscripts/manage_dependent_hosts.pl"
LOGDIR="/var/log/zabbix/externalscripts"
LOCKDIR="/tmp/manage_di"
PIDFILE_DIR="/tmp/manage_di"

mkdir -p "$LOGDIR" "$LOCKDIR" "$PIDFILE_DIR" 2>/dev/null

# Lock на основе аргументов — одинаковые вызовы блокируются,
# разные хосты/параметры работают параллельно
ARGS_HASH=$(echo "$@" | md5sum | cut -d' ' -f1)
PIDFILE="${PIDFILE_DIR}/${ARGS_HASH}.pid"
LOCKFILE="${LOCKDIR}/${ARGS_HASH}.lock"
TS=$(date +%Y%m%d_%H%M%S)
LOGFILE="${LOGDIR}/manage_di_${TS}_${ARGS_HASH}.log"

# Проверяем, не запущен ли уже процесс с теми же аргументами
if [ -f "$PIDFILE" ]; then
    OLD_PID=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then
        echo "$(date): Same args already running (PID $OLD_PID, hash $ARGS_HASH), skipping" >> "$LOGDIR/manage_di_skipped.log"
        exit 0
    else
        # Процесс уже умер — чистим
        rm -f "$PIDFILE" "$LOCKFILE"
    fi
fi

# Запуск
setsid "$SCRIPT" "$@" > "$LOGFILE" 2>&1 &
echo $! > "$PIDFILE"

# Очистка логов старше 1 дней
find "$LOGDIR" -name "manage_di_*.log" -mtime +1 -delete 2>/dev/null

exit 0
