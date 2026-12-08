# zabbix-templates

Шаблоны, скрипты и конфигурационные файлы для Zabbix 7.x. Дерево каталогов
повторяет layout файловой системы сервера/агента, чтобы файлы можно было
копировать целиком:

```
server/etc/zabbix/                    → /etc/zabbix/
server/usr/lib/zabbix/alertscripts/   → /usr/lib/zabbix/alertscripts/
agent/zabbix/                         → /etc/zabbix/
templates/                            # импортируемые XML/YAML-шаблоны
scripts/                              # разовые скрипты (клонирование хостов и т.п.)
```

## Contents

| Каталог | Что внутри |
|---|---|
| `server/etc/zabbix/alertscripts.conf` | общий конфиг всех alert-скриптов |
| `server/etc/zabbix/external/` | ExternalScripts: парсеры проверок (dhcp, dns, icmp, ntp, radius, smtp), скрипты MFI/Panasonic/WLC, конфиг smsd |
| `server/etc/zabbix/web/` | правки веб-интерфейса |
| `server/usr/lib/zabbix/alertscripts/` | обработчики событий: управление зависимыми хостами/items, рестарт порта PoE → [README](server/usr/lib/zabbix/alertscripts/README.md) |
| `agent/zabbix/externalscripts/` | UserParameter-скрипты агента (megaRAID, adaptec, iscsi) |
| `templates/` | шаблоны: camera, printers, raid, sensors, services, switches, ups |

## Alert scripts

Скрипты обработчиков событий читают один общий конфиг — параметры не зашиты
в код. Установка, таблица ключей и описание каждого скрипта:
[`server/usr/lib/zabbix/alertscripts/README.md`](server/usr/lib/zabbix/alertscripts/README.md).

Быстрый старт:

```bash
cp -a server/usr/lib/zabbix/ /usr/lib/zabbix/
install -m 600 -o root -g zabbix server/etc/zabbix/alertscripts.conf /etc/zabbix/alertscripts.conf
$EDITOR /etc/zabbix/alertscripts.conf      # ZABBIX_URL + ZABBIX_API_TOKEN
```

Зависимости: `perl`, `HTTP::Tiny`, `JSON` (или core `JSON::PP`), `Sys::Syslog`;
для `restart_port_snmp.pl` — `Net::SNMP` и `eyelib` из Eye (`/opt/Eye/scripts`).

## Лицензия

MIT, см. [LICENSE](LICENSE).
