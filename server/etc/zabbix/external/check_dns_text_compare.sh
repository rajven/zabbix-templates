#!/bin/bash
# check_dns_text_compare.sh
# Сравнение ТЕКСТОВЫХ DNS-ответов с двух серверов (эталон vs проверяемый)
#
# Параметры:
# $1 - эталонный DNS-сервер
# $2 - проверяемый DNS-сервер
# $3 - доменное имя
# $4 - тип записи (TXT/PTR/CNAME/...), по умолчанию TXT
# $5 - ожидаемое значение (опционально)

REF_DNS="$1"
TEST_DNS="$2"
DOMAIN="$3"
QUERY_TYPE="${4:-TXT}"
EXPECTED_VALUE="$5"

if [ -z "$REF_DNS" ] || [ -z "$TEST_DNS" ] || [ -z "$DOMAIN" ]; then
    echo '{"status": 3, "status_text": "UNKNOWN", "message": "Usage: check_dns_text_compare.sh REF_DNS TEST_DNS DOMAIN [TYPE] [EXPECTED]"}'
    exit 3
fi

# Проверка наличия dig
if ! command -v dig >/dev/null 2>&1; then
    echo '{"status": 3, "status_text": "UNKNOWN", "message": "dig command not found"}'
    exit 3
fi

# -----------------------------------------------------------------
# Функция: получить текстовый ответ от DNS и нормализовать его
# -----------------------------------------------------------------
get_text_response() {
    local server="$1"
    local domain="$2"
    local qtype="$3"
    
    # Выполняем dig с таймаутом 5с, +short для чистого вывода
    local raw
    raw=$(dig "@$server" "$domain" "$qtype" +short +time=5 +tries=2 2>/dev/null)
    local dig_exit=$?
    
    if [ $dig_exit -ne 0 ]; then
        echo "__ERROR__:dig failed with exit code $dig_exit"
        return 1
    fi
    
    # Нормализация:
    # 1. Убираем кавычки (TXT записи обычно в кавычках)
    # 2. Убираем лишние пробелы
    # 3. Сортируем строки (на случай, если порядок строк может отличаться)
    # 4. Склеиваем обратно через пробел
    local normalized
    normalized=$(echo "$raw" | tr -d '"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -v '^$' | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')
    
    echo "$normalized"
}

# -----------------------------------------------------------------
# Экранирование для JSON
# -----------------------------------------------------------------
json_escape() {
    printf '%s' "$1" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))' 2>/dev/null || \
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\t/\\t/g; s/\r/\\r/g' | tr '\n' ' '
}

# -----------------------------------------------------------------
# Получаем ответы
# -----------------------------------------------------------------
REF_RESPONSE=$(get_text_response "$REF_DNS" "$DOMAIN" "$QUERY_TYPE")
REF_EXIT=$?
TEST_RESPONSE=$(get_text_response "$TEST_DNS" "$DOMAIN" "$QUERY_TYPE")
TEST_EXIT=$?

# Подготовка для JSON
REF_RAW=$(dig "@$REF_DNS" "$DOMAIN" "$QUERY_TYPE" +short +time=5 +tries=2 2>/dev/null)
TEST_RAW=$(dig "@$TEST_DNS" "$DOMAIN" "$QUERY_TYPE" +short +time=5 +tries=2 2>/dev/null)

REF_JSON=$(json_escape "$REF_RAW")
TEST_JSON=$(json_escape "$TEST_RAW")
DOMAIN_JSON=$(json_escape "$DOMAIN")
MSG_JSON=""

# -----------------------------------------------------------------
# Определение статуса
# -----------------------------------------------------------------
FINAL_STATUS=0
FINAL_STATUS_TEXT="OK"
MATCH="true"
EXPECTED_MATCH="null"
DETAILS=""

# 1. Проверяем, что оба сервера ответили
if [ $REF_EXIT -ne 0 ]; then
    FINAL_STATUS=2
    FINAL_STATUS_TEXT="CRITICAL"
    MATCH="false"
    DETAILS="Reference DNS ($REF_DNS) query failed"
elif [ $TEST_EXIT -ne 0 ]; then
    FINAL_STATUS=2
    FINAL_STATUS_TEXT="CRITICAL"
    MATCH="false"
    DETAILS="Test DNS ($TEST_DNS) query failed"
# 2. Сравниваем нормализованные текстовые ответы
elif [ "$REF_RESPONSE" = "$TEST_RESPONSE" ]; then
    FINAL_STATUS=0
    FINAL_STATUS_TEXT="OK"
    MATCH="true"
    if [ -z "$REF_RESPONSE" ]; then
        DETAILS="Both servers returned empty response (NXDOMAIN or no record)"
    else
        DETAILS="Responses match: '$REF_RESPONSE'"
    fi
else
    FINAL_STATUS=2
    FINAL_STATUS_TEXT="CRITICAL"
    MATCH="false"
    DETAILS="Responses differ. Ref='$REF_RESPONSE' Test='$TEST_RESPONSE'"
fi

# 3. Проверка ожидаемого значения (опционально)
if [ -n "$EXPECTED_VALUE" ]; then
    # Нормализуем expected так же
    EXPECTED_NORM=$(echo "$EXPECTED_VALUE" | tr -d '"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -v '^$' | sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')
    
    if [ "$REF_RESPONSE" = "$EXPECTED_NORM" ] || [ "$TEST_RESPONSE" = "$EXPECTED_NORM" ]; then
        EXPECTED_MATCH="true"
    else
        EXPECTED_MATCH="false"
        if [ "$FINAL_STATUS" -eq 0 ]; then
            FINAL_STATUS=2
            FINAL_STATUS_TEXT="CRITICAL"
            MATCH="false"
            DETAILS="$DETAILS. Expected '$EXPECTED_NORM' not found."
        fi
    fi
fi

# -----------------------------------------------------------------
# JSON-вывод
# -----------------------------------------------------------------
cat <<EOF
{
    "status": $FINAL_STATUS,
    "status_text": "$FINAL_STATUS_TEXT",
    "match": $MATCH,
    "expected_match": $EXPECTED_MATCH,
    "domain": $DOMAIN_JSON,
    "query_type": "$QUERY_TYPE",
    "ref_dns": "$REF_DNS",
    "test_dns": "$TEST_DNS",
    "ref_response": $REF_JSON,
    "test_response": $TEST_JSON,
    "ref_normalized": $(json_escape "$REF_RESPONSE"),
    "test_normalized": $(json_escape "$TEST_RESPONSE"),
    "details": $(json_escape "$DETAILS")
}
EOF

exit $FINAL_STATUS
