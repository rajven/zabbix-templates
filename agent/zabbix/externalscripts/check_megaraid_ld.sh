#!/bin/bash
# Проверка состояния логических томов MegaRAID через storcli.
# Возвращает JSON для Zabbix LLD.

STORCLI="/opt/MegaRAID/storcli/storcli64"

# Проверка наличия storcli
if [ ! -x "$STORCLI" ]; then
    echo '{"error":"storcli not found or not executable","vds":[],"total":0,"optimal":0,"degraded":0,"offline":0,"other":0}'
    exit 0
fi

TMPFILE=$(mktemp /tmp/STORCLI_LD.XXXXXX)
trap 'rm -f "$TMPFILE"' EXIT

# Запрос списка томов (sudo может потребоваться — см. ниже)
"$STORCLI" /c0 /vall show > "$TMPFILE" 2>/dev/null

# Карта состояний -> числовой код
state_code() {
    case "$1" in
        Optl) echo 0 ;;   # Optimal
        Dgrd) echo 1 ;;   # Degraded
        Pdgd) echo 1 ;;   # Partially Degraded
        OfLn) echo 2 ;;   # Offline
        Rec)  echo 3 ;;   # Rebuilding
        Msng) echo 4 ;;   # Missing
        *)    echo 5 ;;   # Other / Unknown
    esac
}

# Собираем массив томов
vds_json="["
total=0
optimal=0
degraded=0
offline=0
other=0
first=1

while read -r line; do
    dg_vd=$(echo "$line" | awk '{print $1}')
    raid_type=$(echo "$line" | awk '{print $2}')
    state=$(echo "$line" | awk '{print $3}')
    name=$(echo "$line" | awk '{print $NF}')

    # Защита: строка должна начинаться с DG/VD вида число/число
    [[ "$dg_vd" =~ ^[0-9]+/[0-9]+$ ]] || continue

    # В ключе элемента Zabbix нельзя использовать '/', заменяем на '_'
    vd_id="${dg_vd//\//_}"

    code=$(state_code "$state")
    total=$((total + 1))
    case "$code" in
        0) optimal=$((optimal + 1)) ;;
        1) degraded=$((degraded + 1)) ;;
        2) offline=$((offline + 1)) ;;
        *) other=$((other + 1)) ;;
    esac

    [ $first -eq 0 ] && vds_json="${vds_json},"
    first=0

    vds_json="${vds_json}{\"vd_id\":\"${vd_id}\",\"dg_vd\":\"${dg_vd}\",\"type\":\"${raid_type}\",\"state\":\"${state}\",\"state_code\":${code},\"name\":\"${name}\"}"
done < <(grep -E '^[0-9]+/[0-9]+' "$TMPFILE")

vds_json="${vds_json}]"

>/etc/zabbix/externalscripts/storcli.log

cat <<EOF
{
  "vds": ${vds_json},
  "total": ${total},
  "optimal": ${optimal},
  "degraded": ${degraded},
  "offline": ${offline},
  "other": ${other}
}
EOF

