#!/bin/bash
# Мониторинг SMART статуса физических дисков MegaRAID через storcli.
# Возвращает JSON для Zabbix LLD.

STORCLI="/opt/MegaRAID/storcli/storcli64"

# Проверка наличия storcli
if [ ! -x "$STORCLI" ]; then
    echo '{"error":"storcli not found or not executable","disks":[],"total":0,"failed":0}'
    exit 0
fi

OUTPUT=$(mktemp /tmp/STORCLI_PD.XXXXXX)
trap 'rm -f "$OUTPUT"' EXIT

sudo "$STORCLI" /c0 /eall /sall show all > "$OUTPUT" 2>/dev/null

PD_ID=""
MODEL=""
SMART=""
SN=""
MANUFACTURER=""

disks_json="["
total=0
failed=0
first=1

while read -r line; do
    # Найти строку с Drive /c0/eXXX/sYYY
    if echo "$line" | grep -qE '^Drive /c[0-9]+/e[0-9]+/s[0-9]+'; then
        EID=$(echo "$line" | sed -n 's|.*e\([0-9]\+\)/s\([0-9]\+\).*|\1|p')
        SLOT=$(echo "$line" | sed -n 's|.*s\([0-9]\+\).*|\1|p')
        PD_ID="${EID}:${SLOT}"
        continue
    fi

    # SN
    if echo "$line" | grep -qE '^SN ='; then
        SN=$(echo "$line" | cut -d '=' -f2 | sed 's/^[[:space:]]*//')
        continue
    fi

    # Manufacturer Id
    if echo "$line" | grep -qE '^Manufacturer Id'; then
        MANUFACTURER=$(echo "$line" | cut -d '=' -f2 | sed 's/^[[:space:]]*//')
        continue
    fi

    # Модель
    if echo "$line" | grep -q 'Model Number'; then
        MODEL=$(echo "$line" | cut -d '=' -f2 | sed 's/^[[:space:]]*//')
        continue
    fi

    # Статус SMART
    if echo "$line" | grep -q 'S.M.A.R.T alert flagged by drive'; then
        SMART=$(echo "$line" | cut -d '=' -f2 | sed 's/^[[:space:]]*//')
        continue
    fi

    # End disk section
    if echo "$line" | grep -q 'Inquiry Data'; then
        # Кодирование SMART статуса
        if [[ "$SMART" == "No" ]]; then
            smart_code=0
            smart_status="OK"
        else
            smart_code=1
            smart_status="Fail"
            failed=$((failed + 1))
        fi
        
        total=$((total + 1))
        
        # Формирование JSON объекта
        [ $first -eq 0 ] && disks_json="${disks_json},"
        first=0
        
        # Экранирование специальных символов в строках
        full_model="${MANUFACTURER} ${MODEL}"
        full_model=$(echo "$full_model" | sed 's/"/\\"/g')
        sn_escaped=$(echo "$SN" | sed 's/"/\\"/g')
        
        disks_json="${disks_json}{\"pd_id\":\"${PD_ID}\",\"model\":\"${full_model}\",\"sn\":\"${sn_escaped}\",\"smart\":\"${smart_status}\",\"smart_code\":${smart_code}}"
        
        # Сброс переменных
        PD_ID=""
        MODEL=""
        SMART=""
        SN=""
        MANUFACTURER=""
    fi

done < "$OUTPUT"

disks_json="${disks_json}]"

>/etc/zabbix/externalscripts/storcli.log

cat <<EOF
{
  "disks": ${disks_json},
  "total": ${total},
  "failed": ${failed}
}
EOF
