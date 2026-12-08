#!/bin/bash
# Мониторинг Adaptec RAID через arcconf.
# Возвращает JSON для Zabbix LLD.

ARCCONF="/usr/StorMan/arcconf"
CID="${1:-1}"

if [ ! -x "$ARCCONF" ]; then
    echo '{"error":"arcconf not found or not executable","controllers":[],"arrays":[],"logicals":[],"physicals":[]}'
    exit 0
fi

OUTPUT=$(mktemp /tmp/arcconf.XXXXXX)
trap 'rm -f "$OUTPUT"' EXIT

# Запуск arcconf (с sudo если нужно)
if [ "$(id -u)" -eq 0 ]; then
    "$ARCCONF" list "$CID" > "$OUTPUT" 2>/dev/null
else
    sudo "$ARCCONF" list "$CID" > "$OUTPUT" 2>/dev/null
fi

# Проверка, что файл не пустой
if [ ! -s "$OUTPUT" ]; then
    echo '{"error":"arcconf returned no data","controllers":[],"arrays":[],"logicals":[],"physicals":[]}'
    exit 0
fi

# Парсинг контроллеров
controllers_json="["
first=1
while IFS= read -r line; do
    # Ищем строки вида "   Controller 1:             : Optimal, ..."
    if echo "$line" | grep -qE '^\s+Controller [0-9]+:'; then
        ctrl_id=$(echo "$line" | sed -n 's/.*Controller \([0-9]*\):.*/\1/p')
        # Извлекаем статус и остальные поля после второго двоеточия
        info=$(echo "$line" | cut -d':' -f3- | sed 's/^[[:space:]]*//')
        status=$(echo "$info" | awk -F',' '{print $1}' | sed 's/[[:space:]]*$//')
        slot=$(echo "$info" | awk -F',' '{print $2}' | sed 's/[[:space:]]*Slot[[:space:]]*//;s/[[:space:]]*$//')
        mode=$(echo "$info" | awk -F',' '{print $3}' | sed 's/[[:space:]]*$//')
        name=$(echo "$info" | awk -F',' '{print $4}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        serial=$(echo "$info" | awk -F',' '{print $5}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        wwn=$(echo "$info" | awk -F',' '{print $6}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        
        status_code=0
        [[ "$status" != "Optimal" ]] && status_code=1
        
        [ $first -eq 0 ] && controllers_json="${controllers_json},"
        first=0
        
        name_escaped=$(echo "$name" | sed 's/"/\\"/g')
        controllers_json="${controllers_json}{\"id\":${ctrl_id},\"status\":\"${status}\",\"status_code\":${status_code},\"name\":\"${name_escaped}\",\"serial\":\"${serial}\",\"wwn\":\"${wwn}\"}"
    fi
done < "$OUTPUT"
controllers_json="${controllers_json}]"

# Парсинг массивов
arrays_json="["
first=1
while IFS= read -r line; do
    # Ищем строки вида "   Array 0                   : Ok (SAS, 160223232 MB, 0 MB)"
    if echo "$line" | grep -qE '^\s+Array [0-9]+'; then
        arr_id=$(echo "$line" | sed -n 's/.*Array \([0-9]*\).*/\1/p')
        info=$(echo "$line" | cut -d':' -f2- | sed 's/^[[:space:]]*//')
        status=$(echo "$info" | awk '{print $1}')
        iface=$(echo "$info" | sed -n 's/.*(\([^,]*\),.*/\1/p')
        total_mb=$(echo "$info" | sed -n 's/.*TotalSize \([0-9]*\) MB,.*/\1/p')
        free_mb=$(echo "$info" | sed -n 's/.*FreeSpace \([0-9]*\) MB).*/\1/p')
        
        status_code=0
        [[ "$status" != "Ok" ]] && status_code=1
        
        [ $first -eq 0 ] && arrays_json="${arrays_json},"
        first=0
        
        arrays_json="${arrays_json}{\"id\":${arr_id},\"status\":\"${status}\",\"status_code\":${status_code},\"interface\":\"${iface}\",\"total_mb\":${total_mb:-0},\"free_mb\":${free_mb:-0}}"
    fi
done < "$OUTPUT"
arrays_json="${arrays_json}]"

# Парсинг логических устройств
logicals_json="["
first=1
while IFS= read -r line; do
    # Ищем строки вида "   Logical 0                 : Optimal (10(ADM), Data, 53407616 MB) LogicalDrv 0"
    if echo "$line" | grep -qE '^\s+Logical [0-9]+'; then
        ld_id=$(echo "$line" | sed -n 's/.*Logical \([0-9]*\).*/\1/p')
        info=$(echo "$line" | cut -d':' -f2- | sed 's/^[[:space:]]*//')
        status=$(echo "$info" | awk '{print $1}')
        # Извлекаем имя после закрывающей скобки
        name=$(echo "$info" | sed -n 's/.*)[[:space:]]*\(.*\)/\1/p' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        
        status_code=0
        [[ "$status" != "Optimal" ]] && status_code=1
        
        [ $first -eq 0 ] && logicals_json="${logicals_json},"
        first=0
        
        name_escaped=$(echo "$name" | sed 's/"/\\"/g')
        logicals_json="${logicals_json}{\"id\":${ld_id},\"status\":\"${status}\",\"status_code\":${status_code},\"name\":\"${name_escaped}\"}"
    fi
done < "$OUTPUT"
logicals_json="${logicals_json}]"

# Парсинг физических устройств
physicals_json="["
first=1
while IFS= read -r line; do
    # Ищем строки вида "   Physical 0,24             : Online (SAS, 512 Bytes, 13351936MB, WDC     , WUH721414AL5204 , Hard Drive) ..."
    if echo "$line" | grep -qE '^\s+Physical [0-9]+,[0-9]+'; then
        pd_chan=$(echo "$line" | sed -n 's/.*Physical \([0-9]*\),.*/\1/p')
        pd_id=$(echo "$line" | sed -n 's/.*Physical [0-9]*,\([0-9]*\).*/\1/p')
        pd_key="${pd_chan}_${pd_id}"
        
        info=$(echo "$line" | cut -d':' -f2- | sed 's/^[[:space:]]*//')
        state=$(echo "$info" | awk '{print $1}')
        iface=$(echo "$info" | sed -n 's/.*(\([^,]*\),.*/\1/p')
        size_mb=$(echo "$info" | sed -n 's/.*, \([0-9]*\)MB,.*/\1/p')
        vendor=$(echo "$info" | awk -F',' '{print $4}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        model=$(echo "$info" | awk -F',' '{print $5}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        type=$(echo "$info" | awk -F',' '{print $6}' | sed 's/^[[:space:]]*//;s/^[[:space:]]*$//;s/)$//')
        wwn=$(echo "$info" | awk -F',' '{print $7}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        location=$(echo "$info" | sed -n 's/.*\[Enclosure \([0-9]*\), Slot \([0-9]*\).*/E\1_S\2/p')
        [ -z "$location" ] && location="E${pd_chan}_S${pd_id}"
        
        state_code=0
        [[ "$state" != "Online" && "$state" != "Ready" ]] && state_code=1
        
        [ $first -eq 0 ] && physicals_json="${physicals_json},"
        first=0
        
        vendor_escaped=$(echo "$vendor" | sed 's/"/\\"/g')
        model_escaped=$(echo "$model" | sed 's/"/\\"/g')
        physicals_json="${physicals_json}{\"pd_key\":\"${pd_key}\",\"channel\":${pd_chan},\"id\":${pd_id},\"state\":\"${state}\",\"state_code\":${state_code},\"interface\":\"${iface}\",\"size_mb\":${size_mb:-0},\"vendor\":\"${vendor_escaped}\",\"model\":\"${model_escaped}\",\"type\":\"${type}\",\"wwn\":\"${wwn}\",\"location\":\"${location}\"}"
    fi
done < "$OUTPUT"
physicals_json="${physicals_json}]"

cat <<EOF
{
  "controllers": ${controllers_json},
  "arrays": ${arrays_json},
  "logicals": ${logicals_json},
  "physicals": ${physicals_json}
}
EOF
