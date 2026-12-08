#!/bin/bash

# Параметры (все обязательные сначала):
# $1 - Radius-сервер (обязательный)
# $2 - Имя пользователя (обязательный)
# $3 - Пароль (обязательный)
# $4 - Порт (опционально, по умолчанию 1812)
# $5 - Файл конфигурации (опционально, по умолчанию /etc/raddb/client.conf)
# $6 - Таймаут (опционально, по умолчанию 10)
# $7 - Количество попыток (опционально, по умолчанию 3)

SERVER="$1"
USERNAME="$2"
PASSWORD="$3"
PORT="${4:-1812}"
CONFIG_FILE="${5:-/etc/raddb/client.conf}"
TIMEOUT="${6:-10}"
RETRIES="${7:-3}"

# Проверка обязательных параметров
if [ -z "$SERVER" ] || [ -z "$USERNAME" ] || [ -z "$PASSWORD" ]; then
    echo '{"status": 3, "message": "Missing required parameters: SERVER, USERNAME, PASSWORD"}'
    exit 3
fi

# Проверка наличия файла конфигурации
if [ ! -f "$CONFIG_FILE" ]; then
    echo "{\"status\": 3, \"message\": \"Config file not found: $CONFIG_FILE\"}"
    exit 3
fi

# Формируем команду
CMD="/usr/lib/nagios/plugins/check_radius -H $SERVER -P $PORT -F $CONFIG_FILE -u $USERNAME -p $PASSWORD -t $TIMEOUT -r $RETRIES"

# Выполняем проверку
OUTPUT=$($CMD 2>&1)
EXIT_CODE=$?

# Определяем статус
if echo "$OUTPUT" | grep -qi "Auth OK"; then
    STATUS_TEXT="OK"
    EXIT_CODE=0
elif echo "$OUTPUT" | grep -qi "Unexpected result code"; then
    STATUS_TEXT="CRITICAL"
    EXIT_CODE=2
elif echo "$OUTPUT" | grep -qi "timeout\|No response"; then
    STATUS_TEXT="CRITICAL"
    EXIT_CODE=2
else
    if [ $EXIT_CODE -eq 0 ]; then
        STATUS_TEXT="OK"
    elif [ $EXIT_CODE -eq 1 ]; then
        STATUS_TEXT="WARNING"
    elif [ $EXIT_CODE -eq 2 ]; then
        STATUS_TEXT="CRITICAL"
    else
        STATUS_TEXT="UNKNOWN"
        EXIT_CODE=3
    fi
fi

# Парсим время ответа
RESPONSE_TIME=$(echo "$OUTPUT" | grep -oE '[0-9]+\.[0-9]+ seconds' | grep -oE '[0-9]+\.[0-9]+' | head -1)
RESULT_CODE=$(echo "$OUTPUT" | grep -oE 'result code [0-9]+' | grep -oE '[0-9]+')

# Формируем JSON
echo "{
    \"status\": $EXIT_CODE,
    \"status_text\": \"$STATUS_TEXT\",
    \"server\": \"$SERVER:$PORT\",
    \"username\": \"$USERNAME\",
    \"response_time\": ${RESPONSE_TIME:-null},
    \"result_code\": ${RESULT_CODE:-null},
    \"timeout\": $TIMEOUT,
    \"retries\": $RETRIES,
    \"message\": \"$OUTPUT\"
}"
