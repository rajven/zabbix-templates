#!/bin/bash

# Параметры:
# $1 - DNS-сервер
# $2 - Доменное имя
# $3 - Ожидаемое значение (опционально)

DNS_SERVER="$1"
DOMAIN="$2"
EXPECTED_VALUE="$3"

if [ -z "$DNS_SERVER" ] || [ -z "$DOMAIN" ]; then
    echo '{"status": 3, "message": "Missing parameters"}'
    exit 3
fi

# Формируем команду
CMD="/usr/lib/nagios/plugins/check_dns -t 2 -H $DOMAIN -s $DNS_SERVER"
# [ -n "$EXPECTED_VALUE" ] && CMD="$CMD -a $EXPECTED_VALUE"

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

# Парсим время ответа из текста
TIME=$(echo "$TEXT" | grep -oE '[0-9]+\.[0-9]+' | head -1)

# -----------------------------------------------------------------
# Парсим IP-адреса с сортировкой: сначала IPv4, потом IPv6
# -----------------------------------------------------------------

# Извлекаем все IPv4 адреса
IPS4=$(echo "$TEXT" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}')

# Извлекаем все IPv6 адреса
IPS6=$(echo "$TEXT" | grep -oE '([0-9a-fA-F]{1,4}:){1,7}[0-9a-fA-F]{1,4}')

# Сортируем IPv4 (по ip-адресу)
if [ -n "$IPS4" ]; then
    IPS4_SORTED=$(echo "$IPS4" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tr '\n' ',' | sed 's/,$//')
else
    IPS4_SORTED=""
fi

# Сортируем IPv6 (по ip-адресу)
if [ -n "$IPS6" ]; then
    IPS6_SORTED=$(echo "$IPS6" | sort | tr '\n' ',' | sed 's/,$//')
else
    IPS6_SORTED=""
fi

# Объединяем: сначала IPv4, потом IPv6
if [ -n "$IPS4_SORTED" ] && [ -n "$IPS6_SORTED" ]; then
    ALL_IPS="${IPS4_SORTED},${IPS6_SORTED}"
elif [ -n "$IPS4_SORTED" ]; then
    ALL_IPS="$IPS4_SORTED"
elif [ -n "$IPS6_SORTED" ]; then
    ALL_IPS="$IPS6_SORTED"
else
    ALL_IPS=""
fi

# -----------------------------------------------------------------
# Парсим performance data
# -----------------------------------------------------------------

# Извлекаем время из perfdata
PERF_TIME=$(echo "$PERFDATA" | grep -oE 'time=[0-9.]+' | cut -d'=' -f2)

# Извлекаем все метрики в JSON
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

# Формируем JSON
echo "{
    \"status\": $EXIT_CODE,
    \"status_text\": \"$STATUS_TEXT\",
    \"response_time\": ${PERF_TIME:-$TIME},
    \"ips\": \"$ALL_IPS\",
    \"ipv4\": \"$IPS4_SORTED\",
    \"ipv6\": \"$IPS6_SORTED\",
    \"domain\": \"$DOMAIN\",
    \"dns_server\": \"$DNS_SERVER\",
    \"message\": \"$TEXT\",
    \"perfdata\": $PERF_JSON
}"
