#!/bin/bash

# Параметры:
# $1 - NTP-сервер (обязательный)
# $2 - Предупреждение в секундах (опционально, по умолчанию 60)
# $3 - Критический порог в секундах (опционально, по умолчанию 120)

NTP_SERVER="$1"
WARNING="${2:-60}"
CRITICAL="${3:-120}"

if [ -z "$NTP_SERVER" ]; then
    echo '{"status": 3, "message": "Missing parameter: NTP_SERVER required"}'
    exit 3
fi

# Формируем команду
CMD="/usr/lib/nagios/plugins/check_ntp_time -H $NTP_SERVER -w $WARNING -c $CRITICAL"

# Выполняем проверку
OUTPUT=$($CMD 2>&1)
EXIT_CODE=$?

# Разделяем вывод на текст и performance data
if echo "$OUTPUT" | grep -q "|"; then
    TEXT=$(echo "$OUTPUT" | cut -d'|' -f1)
    PERFDATA=$(echo "$OUTPUT" | cut -d'|' -f2)
else
    TEXT="$OUTPUT"
    PERFDATA=""
fi

# Парсим смещение времени из текста
# Пример: "NTP OK: Offset -0.0009103119373 secs"
# Пример: "NTP WARNING: Offset 65.123 secs"
OFFSET=$(echo "$TEXT" | grep -oE 'Offset [-0-9.]+' | grep -oE '[-0-9.]+')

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
# Пример: offset=-0.000910s;60.000000;120.000000;

# Функция для извлечения значений из perfdata
get_perf_value() {
    local key="$1"
    echo "$PERFDATA" | grep -oE "$key=[^;]+" | cut -d'=' -f2 | sed 's/[^0-9.-]//g'
}

# Извлекаем offset из perfdata (если есть)
PERF_OFFSET=$(get_perf_value "offset")

# Собираем perfdata в JSON
PERF_JSON="{"
if [ -n "$PERFDATA" ]; then
    # Разбиваем на отдельные метрики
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
    \"ntp_server\": \"$NTP_SERVER\",
    \"offset_seconds\": ${PERF_OFFSET:-$OFFSET},
    \"warning_threshold\": $WARNING,
    \"critical_threshold\": $CRITICAL,
    \"message\": \"$TEXT\",
    \"perfdata\": $PERF_JSON
}"
