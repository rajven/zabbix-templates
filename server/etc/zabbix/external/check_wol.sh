#!/bin/bash

HOST="$1"
SERVER="$2"
PORT="${3:-2001}"
TIMEOUT="${4:-5}"

print_json() {
    printf '{\n'
    printf '    "status": %s,\n' "$EXIT_CODE"
    printf '    "status_text": "%s",\n' "$STATUS_TEXT"
    printf '    "host_status": "%s",\n' "$HOST_STATUS"
    printf '    "server": "%s:%s",\n' "$SERVER" "$PORT"
    printf '    "host": "%s",\n' "$HOST"
    printf '    "message": "%s"\n' "$1"
    printf '}\n'
}

if ! exec 3<>"/dev/tcp/$SERVER/$PORT"; then
    STATUS_TEXT="CRITICAL"
    HOST_STATUS="UNKNOWN"
    EXIT_CODE=2
    print_json "connection_failed"
    exit 0
fi

if ! printf 'STAT %s;\r\n' "$HOST" >&3; then
    exec 3>&-
    STATUS_TEXT="CRITICAL"
    HOST_STATUS="UNKNOWN"
    EXIT_CODE=2
    print_json "write_failed"
    exit 0
fi

if ! IFS= read -r -t "$TIMEOUT" response <&3; then
    exec 3>&-
    STATUS_TEXT="CRITICAL"
    HOST_STATUS="UNKNOWN"
    EXIT_CODE=2
    print_json "timeout"
    exit 0
fi

response="${response%$'\r'}"

printf 'QUIT;\r\n' >&3 2>/dev/null
exec 3>&-

case "$response" in
    "HOST $HOST UP")
        STATUS_TEXT="OK"
        HOST_STATUS="UP"
        EXIT_CODE=0
        print_json "$response"
        ;;

    "HOST $HOST DOWN")
        STATUS_TEXT="OK"
        HOST_STATUS="DOWN"
        EXIT_CODE=0
        print_json "$response"
        ;;

    *)
        STATUS_TEXT="WARNING"
        HOST_STATUS="UNKNOWN"
        EXIT_CODE=1
        print_json "invalid_response:$response"
        ;;
esac

exit 0
