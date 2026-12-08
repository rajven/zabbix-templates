#!/bin/bash

# Параметры:
# $1 - SMTP-сервер (обязательный)
# $2 - Порт (обязательный)
# $3 - Отправитель (обязательный)
# $4 - Получатель (обязательный)
# $5 - Тело письма (опционально, по умолчанию "Test email from Zabbix")
# $6 - Предупреждение в секундах (опционально, по умолчанию 15)
# $7 - Критический порог в секундах (опционально, по умолчанию 30)

SMTP_HOST="$1"
SMTP_PORT="$2"
MAILFROM="$3"
MAILTO="$4"
BODY="$5"
WARNING="${6:-15}"
CRITICAL="${7:-30}"

# Проверка обязательных параметров
if [ -z "$SMTP_HOST" ] || [ -z "$SMTP_PORT" ] || [ -z "$MAILFROM" ] || [ -z "$MAILTO" ]; then
    echo '{"status": 3, "message": "Missing required parameters: SMTP_HOST, SMTP_PORT, MAILFROM, MAILTO"}'
    exit 3
fi

# Если тело не передано - используем значение по умолчанию
if [ -z "$BODY" ]; then
    BODY="Test email from Zabbix"
fi

# Формируем команду с правильным экранированием
# Используем массив для аргументов, чтобы избежать проблем с пробелами
CMD=(
    "/usr/lib/nagios/plugins/check_smtp_send"
    "-H" "$SMTP_HOST"
    "-p" "$SMTP_PORT"
    "--mailfrom" "$MAILFROM"
    "--mailto" "$MAILTO"
    "--body" "$BODY"
    "-w" "$WARNING"
    "-c" "$CRITICAL"
)

# Выполняем проверку
OUTPUT=$("${CMD[@]}" 2>&1)
EXIT_CODE=$?

# Разделяем вывод на текст и performance data
if echo "$OUTPUT" | grep -q "|"; then
    TEXT=$(echo "$OUTPUT" | cut -d'|' -f1)
    PERFDATA=$(echo "$OUTPUT" | cut -d'|' -f2)
else
    TEXT="$OUTPUT"
    PERFDATA=""
fi

# Парсим время из текста
TIME=$(echo "$TEXT" | grep -oE '[0-9]+ seconds' | grep -oE '[0-9]+')

# Определяем статус
if echo "$TEXT" | grep -qi "OK"; then
    STATUS_TEXT="OK"
elif echo "$TEXT" | grep -qi "WARNING"; then
    STATUS_TEXT="WARNING"
elif echo "$TEXT" | grep -qi "CRITICAL"; then
    STATUS_TEXT="CRITICAL"
else
    STATUS_TEXT="UNKNOWN"
fi

# Парсим performance data
PERF_ELAPSED=$(echo "$PERFDATA" | grep -oE 'elapsed=[0-9.]+s' | cut -d'=' -f2 | sed 's/s//')

# Собираем perfdata в JSON
PERF_JSON="{"
if [ -n "$PERFDATA" ]; then
    IFS=' ' read -ra METRICS <<< "$PERFDATA"
    FIRST=true
    for METRIC in "${METRICS[@]}"; do
        if [ -n "$METRIC" ]; then
            KEY=$(echo "$METRIC" | cut -d'=' -f1)
            VALUE=$(echo "$METRIC" | cut -d'=' -f2 | cut -d';' -f1)
            if [ "$FIRST" = true ]; then
                PERF_JSON="$PERF_JSON\"$KEY\": \"$VALUE\""
                FIRST=false
            else
                PERF_JSON="$PERF_JSON, \"$KEY\": \"$VALUE\""
            fi
        fi
    done
fi
PERF_JSON="$PERF_JSON}"

# Формируем итоговый JSON
echo "{
    \"status\": $EXIT_CODE,
    \"status_text\": \"$STATUS_TEXT\",
    \"smtp_server\": \"$SMTP_HOST:$SMTP_PORT\",
    \"mailfrom\": \"$MAILFROM\",
    \"mailto\": \"$MAILTO\",
    \"elapsed_seconds\": ${PERF_ELAPSED:-$TIME},
    \"warning_threshold\": $WARNING,
    \"critical_threshold\": $CRITICAL,
    \"message\": \"$TEXT\",
    \"perfdata\": $PERF_JSON
}"
