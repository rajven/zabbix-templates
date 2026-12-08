#!/bin/bash

# Параметры:
# $1 - интерфейс (обязательный)
# $2 - запрашиваемый IP
# $3 - DHCP-сервер (опционально)
# $4 - таймаут (опционально)

INTERFACE="$1"
REQUESTED_IP="$2"
SERVER_IP="$3"
TIMEOUT="$4"

# Проверка обязательных параметров
if [ -z "$INTERFACE" ]; then
    echo '{"status": 3, "message": "Missing required parameter: INTERFACE"}'
    exit 3
fi

# Формируем команду
CMD="/usr/lib/nagios/plugins/check_dhcp -i $INTERFACE"

[ -n "$TIMEOUT" ] && CMD="$CMD -t $TIMEOUT"
[ -n "$SERVER_IP" ] && CMD="$CMD -u -s $SERVER_IP"
[ -n "$REQUESTED_IP" ] && CMD="$CMD -r $REQUESTED_IP"

# Выполняем проверку
OUTPUT=$($CMD 2>&1)
EXIT_CODE=$?

# Парсим вывод
# Пример: "OK: Received 1 DHCPOFFER(s), requested address (192.168.11.252) was offered, max lease time = 28800 sec."
# Пример: "CRITICAL: No DHCPOFFERs were received."

# Определяем статус
if echo "$OUTPUT" | grep -qi "OK"; then
    STATUS_TEXT="OK"
elif echo "$OUTPUT" | grep -qi "WARNING"; then
    STATUS_TEXT="WARNING"
elif echo "$OUTPUT" | grep -qi "CRITICAL"; then
    STATUS_TEXT="CRITICAL"
else
    STATUS_TEXT="UNKNOWN"
fi

# Извлекаем количество полученных DHCPOFFER
OFFERS=$(echo "$OUTPUT" | grep -oE '[0-9]+ DHCPOFFER' | grep -oE '[0-9]+')
OFFERS=${OFFERS:-0}

# Извлекаем предложенный IP
OFFERED_IP=$(echo "$OUTPUT" | grep -oE '\([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\)' | sed 's/[()]//g')

# Извлекаем максимальное время аренды
MAX_LEASE=$(echo "$OUTPUT" | grep -oE 'max lease time = [0-9]+' | grep -oE '[0-9]+')

# Извлекаем DHCP-сервер, который ответил
DHCP_SERVER=$(echo "$OUTPUT" | grep -oE 'from [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+')

# Формируем JSON
echo "{
    \"status\": $EXIT_CODE,
    \"status_text\": \"$STATUS_TEXT\",
    \"interface\": \"$INTERFACE\",
    \"offers\": $OFFERS,
    \"offered_ip\": \"$OFFERED_IP\",
    \"requested_ip\": \"$REQUESTED_IP\",
    \"dhcp_server\": \"$DHCP_SERVER\",
    \"max_lease_seconds\": ${MAX_LEASE:-null},
    \"message\": \"$OUTPUT\"
}"
