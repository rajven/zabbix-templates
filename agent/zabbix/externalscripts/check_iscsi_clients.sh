#!/bin/bash

# Пути к конфигурации и командам
SAVECONFIG="/etc/rtslib-fb-target/saveconfig.json"
[ ! -e "${SAVECONFIG}" ] && SAVECONFIG="/etc/target/saveconfig.json"

TARGETCLI="/bin/targetcli"
JQ="/usr/bin/jq"

# Проверка наличия необходимых файлов и команд
if [ ! -f "$SAVECONFIG" ]; then
    echo '{"error": "saveconfig.json not found", "code": 1}'
    exit 1
fi

if [ ! -x "$TARGETCLI" ]; then
    echo '{"error": "targetcli not found or not executable", "code": 2}'
    exit 2
fi

if [ ! -x "$JQ" ]; then
    echo '{"error": "jq not found or not executable", "code": 3}'
    exit 3
fi

# Получение списка сконфигурированных нод (ACL) с их алиасами
configured_nodes_json=$("$JQ" -r '.targets[].tpgs[].node_acls[] | {node_wwn: .node_wwn, alias: .alias} // {node_wwn: .node_wwn, alias: null}' "$SAVECONFIG" 2>/dev/null | "$JQ" -s '.')

# Получение списка активных сессий через sudo
active_sessions=$("$TARGETCLI" sessions detail 2>/dev/null)

# Парсинг активных сессий - извлекаем alias и WWN
active_sessions_json=$(echo "$active_sessions" | awk '
BEGIN { alias=""; wwn=""; }

/^alias:/ {
    if (wwn != "") {
        printf "{\"alias\":\"%s\",\"wwn\":\"%s\"}\n", alias, wwn;
    }
    alias = ($2 == "sid:" ? "" : $2);
    wwn = "";
}
/^    name:/ {
    if (match($0, /iqn\.[^ ]+/)) {
        wwn = substr($0, RSTART, RLENGTH);
    }
}
END {
    if (wwn != "") {
        printf "{\"alias\":\"%s\",\"wwn\":\"%s\"}\n", alias, wwn;
    }
}' | "$JQ" -s '.')

# Создание массивов для JSON
configured_array="[]"
active_array="[]"
disconnected_array="[]"
active_wwns=""

# Заполнение массива сконфигурированных нод
if [ -n "$configured_nodes_json" ] && [ "$configured_nodes_json" != "[]" ]; then
    configured_array=$(echo "$configured_nodes_json" | "$JQ" 'map({
        wwn: .node_wwn,
    })')
fi

# Заполнение массива активных нод
if [ -n "$active_sessions_json" ] && [ "$active_sessions_json" != "[]" ]; then
    active_array=$(echo "$active_sessions_json" | "$JQ" 'map({
        wwn: .wwn,
        alias: .alias,
        display: (if .alias and .alias != "" and .alias != null then .alias else .wwn end)
    })')
    active_wwns=$(echo "$active_sessions_json" | "$JQ" -r '.[].wwn')
fi

# Поиск неподключенных нод (сконфигурированы, но не активны)
if [ -n "$configured_nodes_json" ] && [ "$configured_nodes_json" != "[]" ]; then
    while IFS= read -r node_json; do
        node_wwn=$(echo "$node_json" | "$JQ" -r '.node_wwn')
        node_alias=$(echo "$node_json" | "$JQ" -r '.alias // ""')

        if [ -n "$node_wwn" ] && [ "$node_wwn" != "null" ]; then
            if ! echo "$active_wwns" | grep -qF "$node_wwn"; then
                display_name="$node_wwn"
                if [ -n "$node_alias" ] && [ "$node_alias" != "" ] && [ "$node_alias" != "null" ]; then
                    display_name="$node_alias"
                fi
                disconnected_array=$(echo "$disconnected_array" | "$JQ" --arg wwn "$node_wwn" --arg display "$display_name" '. + [{wwn: $wwn, display: $display}]')
            fi
        fi
    done <<< "$(echo "$configured_nodes_json" | "$JQ" -c '.[]')"
fi

# Подсчет количеств
configured_count=$(echo "$configured_array" | "$JQ" 'length')
active_count=$(echo "$active_array" | "$JQ" 'length')
disconnected_count=$(echo "$disconnected_array" | "$JQ" 'length')

# Формирование итогового JSON
"$JQ" -n \
    --argjson configured "$configured_array" \
    --argjson active "$active_array" \
    --argjson disconnected "$disconnected_array" \
    --argjson configured_count "$configured_count" \
    --argjson active_count "$active_count" \
    --argjson disconnected_count "$disconnected_count" \
    '{
        configured: $configured,
        active: $active,
        disconnected: $disconnected,
        configured_count: $configured_count,
        active_count: $active_count,
        disconnected_count: $disconnected_count
    }'

