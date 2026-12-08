#!/bin/bash

# Параметры:
# $1 - хост (IP или домен)
# $2 - количество пакетов (опционально, по умолчанию 5)
# $3 - предупреждение (опционально)
# $4 - критический порог (опционально)

HOST="$1"
COUNT="${2:-5}"
WARNING="${3:-200.000ms,40%}"
CRITICAL="${4:-500.000ms,80%}"

if [ -z "$HOST" ]; then
    echo '{"status": 3, "message": "Missing parameter: HOST required"}'
    exit 3
fi

# Формируем команду
CMD="/usr/lib/nagios/plugins/check_icmp -H $HOST -n $COUNT -w $WARNING -c $CRITICAL"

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

# Парсим основные метрики из текста
# Пример вывода: "OK - 8.8.8.8: rta 11.434ms, lost 0%"
# Пример: "WARNING - 8.8.8.8: rta 25.123ms, lost 20%"

# Извлекаем RTA (Round Trip Average)
RTA=$(echo "$TEXT" | grep -oE 'rta [0-9.]+ms' | grep -oE '[0-9.]+')

# Извлекаем процент потерь
LOST=$(echo "$TEXT" | grep -oE 'lost [0-9]+%' | grep -oE '[0-9]+')

# Извлекаем IP адрес
IP=$(echo "$TEXT" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1)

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
# Пример: rta=11.434ms;200.000;500.000;0; pl=0%;40;80;0; rtmax=13.333ms;;;0; rtmin=10.525ms;;;0; jit=1.422ms;40.000;50.000;0;

# Функция для извлечения значений из perfdata
get_perf_value() {
    local key="$1"
    echo "$PERFDATA" | grep -oE "$key=[0-9.]+[a-z%]*" | cut -d'=' -f2 | sed 's/[^0-9.]//g'
}

# Извлекаем все метрики из perfdata
PERF_RTA=$(get_perf_value "rta")
PERF_PL=$(get_perf_value "pl")
PERF_RTMAX=$(get_perf_value "rtmax")
PERF_RTMIN=$(get_perf_value "rtmin")
PERF_JIT=$(get_perf_value "jit")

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
    \"host\": \"$HOST\",
    \"ip\": \"$IP\",
    \"rta_ms\": ${PERF_RTA:-$RTA},
    \"packet_loss_percent\": ${PERF_PL:-$LOST},
    \"rta_max_ms\": ${PERF_RTMAX:-null},
    \"rta_min_ms\": ${PERF_RTMIN:-null},
    \"jitter_ms\": ${PERF_JIT:-null},
    \"packets_sent\": $COUNT,
    \"message\": \"$TEXT\",
    \"perfdata\": $PERF_JSON
}"
