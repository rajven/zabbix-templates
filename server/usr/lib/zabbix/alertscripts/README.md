# Скрипты обработчиков событий (Alert scripts)

Скрипты из `/usr/lib/zabbix/alertscripts`: автоматическое отключение/включение
зависимых хостов и их элементов данных при падении/восстановлении родителя,
и перезагрузка порта коммутатора по SNMP.

Все настройки вынесены в **один общий конфиг** — больше не нужно править
параметры внутри каждого скрипта.

```
server/
├── etc/zabbix/alertscripts.conf              # общий конфиг
└── usr/lib/zabbix/alertscripts/
    ├── lib/alertscripts.sh                   # общая часть для bash-обёрток
    ├── lib/AlertScripts/Common.pm            # общая часть для perl-скриптов
    ├── manage_dependent_hosts.sh             # обёртка (её указывает media type)
    ├── manage_dependent_hosts.pl
    ├── manage_dependent_items.sh
    ├── manage_dependent_items.pl
    └── restart_port_snmp.pl
```

## Установка

```bash
cp -a server/usr/lib/zabbix/ /usr/lib/zabbix/
install -d -m 750 -o zabbix -g zabbix /var/lib/zabbix/disabled_items
install -d -m 755 -o zabbix -g zabbix /var/log/zabbix/externalscripts
install -m 600 -o root -g zabbix server/etc/zabbix/alertscripts.conf /etc/zabbix/alertscripts.conf
```

После этого кладём токен API в конфиг (или в переменную окружения — см. ниже)
и проверяем:

```bash
/usr/lib/zabbix/alertscripts/manage_dependent_items.sh test-host PROBLEM
grep . /var/log/zabbix/externalscripts/manage_di_*.log | tail
```

## Общий конфиг

`alertscripts.conf` ищется в порядке приоритета:

1. переменная окружения `ALERTSCRIPTS_CONF` (полный путь к файлу);
2. `/etc/zabbix/alertscripts.conf`;
3. `alertscripts.conf` рядом со скриптами (`/usr/lib/zabbix/alertscripts/`).

Формат — простые строки `KEY=value` и комментарии `#`. Значения **не должны**
содержать `${VAR}`, обратные кавычки и прочие конструкции shell: файл читают два
разных парсера — bash (`lib/alertscripts.sh`) и perl (`lib/AlertScripts/Common.pm`),
и оба они понимают только `KEY=value`.

Переменная окружения с тем же именем, что и ключ, перекрывает значение из файла.
Поэтому токен можно вообще не хранить на диске:

```bash
ZABBIX_API_TOKEN=xxxx perl /usr/lib/zabbix/alertscripts/manage_dependent_items.pl host PROBLEM
```

Если скрипту нужен ключ, которого в конфиге нет, он не делает вид, что всё в
порядке, а падает с сообщением вида
`Required config key 'ITEMS_STATE_DIR' is missing from /etc/zabbix/alertscripts.conf` —
то есть при обновлении скриптов достаточно дописать ключи в конфиг.

### Ключи

| Ключ | По умолчанию | Для чего |
|---|---|---|
| `ALERTSCRIPTS_DIR` | каталог со скриптами | Откуда обёртка `.sh` запускает `.pl` и где `manage_dependent_hosts.pl` ищет `manage_dependent_items.pl`; менять не нужно при стандартной установке |
| `ZABBIX_URL` | — | URL `api_jsonrpc.php` |
| `ZABBIX_API_TOKEN` | — | Токен API (Administration → General → API) |
| `ZABBIX_API_SSL_VERIFY` | `0` | `1` — проверять TLS-сертификат |
| `ZABBIX_API_TIMEOUT` | `30` | Таймаут запросов к API, сек |
| `SYSLOG_FACILITY` | `local0` | Facility syslog для всех скриптов |
| `ALERT_LOG_DIR` | `/var/log/zabbix/externalscripts` | Куда обёртки пишут логи запусков |
| `ALERT_LOG_RETENTION` | `1` | Хранить эти логи, дней |
| `ALERT_RUN_DIR` | `/tmp/alertscripts` | Каталог pid/lock-файлов обёрток |
| `ALERT_DEBUG` | `0` | `1` — отладочные строки в лог; можно списком тегов: `restart_port,manage_dependent_items` |
| `DEP_PARENT_TAG` | `parent` | Тег зависимого хоста, значение тега = hostname родителя |
| `DEP_PARENT_DOWN_TAG` | `parent_down` | Тег «родитель упал», ставится отключённому хосту |
| `HOSTS_RUN_PREFIX` | `manage_di` | Префикс имён логов/pid для обёртки hosts |
| `HOSTS_ITEMS_SCRIPT` | пусто | Путь к `manage_dependent_items.pl`; пусто = рядом со скриптом |
| `ITEMS_RUN_PREFIX` | `manage_di` | Префикс имён логов/pid для обёртки items |
| `ITEMS_STATE_DIR` | `/var/lib/zabbix/disabled_items` | Где хранить списки отключённых items |
| `ITEMS_ICMP_ITEM_NAME` | `ICMP ping` | Наличие этого item — признак, что хост надо трогать |
| `ITEMS_ICMP_SKIP_PATTERN` | `^ICMP` | RegExp: такие items никогда не отключаются |
| `ITEMS_HOST_DOWN_TAG` | `host_down` | Тег на самом хосте: `1` — упал, `0` — жив |
| `RESTART_PORT_SLEEP` | `15` | Пауза между shutdown и startup порта, сек |
| `RESTART_PORT_ADMIN_OID` | `.1.3.6.1.2.1.2.2.1.7.` | OID admin-статуса интерфейса |
| `RESTART_PORT_POE_OID_DEFAULT` | `.1.3.6.1.2.1.105.1.1.1.3.1.` | OID POE по умолчанию (dot3PSE) |
| `RESTART_PORT_POE_OID_<vendor_id>` | — | POE OID для вендора из БД, например `RESTART_PORT_POE_OID_3` (Huawei), `..._10` (NetGear) |
| `RESTART_PORT_POE_VALUE_ON` / `_OFF` | `1` / `2` | Значения admin-статуса POE |

В `/etc/zabbix/zabbix_server.conf.d/` удобно держать проверку, что путь совпадает:

```
AlertScriptsPath=/usr/lib/zabbix/alertscripts
```

## Общая библиотека

### `lib/AlertScripts/Common.pm` (perl)

```perl
use FindBin qw($RealBin);
use lib "$RealBin/lib";
use AlertScripts::Common;

as_init('my_script');            # конфиг + openlog
my $dir = as_conf('ITEMS_STATE_DIR');
log_info("что-то произошло");    # stdout + syslog
log_debug("только при ALERT_DEBUG");
my $hosts = zabbix_api('host.get', { output => ['hostid'] });   # die при ошибке
```

* `as_init(TAG)` — читает конфиг, включает отладку и открывает syslog;
* `as_conf(KEY[, FALLBACK])` — env → конфиг → дефолт библиотеки → FALLBACK;
  без FALLBACK отсутствующий ключ = ошибка;
* `as_conf_bool(KEY[, FALLBACK])` — `1/yes/true/on` считается истиной;
* `as_dir()` — каталог со скриптами;
* `log_debug/log_info/log_warn/log_err` — stdout/stderr + syslog;
* `zabbix_api(METHOD, PARAMS)` — JSON-RPC, возвращает `result` или `die`;
* `as_json_encode/as_json_decode` — JSON.pm с откатом на core `JSON::PP`.

### `lib/alertscripts.sh` (bash)

```bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib/alertscripts.sh"
as_load_conf || exit 1
as_run_async "$(as_conf HOSTS_RUN_PREFIX)" manage_dependent_hosts.pl "$@"
```

`as_run_async PREFIX SCRIPT ARGS...` запускает скрипт через `setsid` в фоне,
чтобы Zabbix не ждал окончания работы:

* лог каждого запуска — `$ALERT_LOG_DIR/PREFIX_ГГГГММДД_ЧЧММСС_<hash>.log`;
* блокировка по хешу аргументов: повторный вызов с теми же аргументами, пока
  процесс жив, пропускается и пишется в `PREFIX_skipped.log`; разные хосты при
  этом работают параллельно;
* pid-файлы и логи мёртвых процессов удаляются при следующем запуске;
* старые логи удаляются по `ALERT_LOG_RETENTION`.

## Скрипты

### manage_dependent_hosts.{sh,pl}

Обходит дерево зависимых хостов (тег `DEP_PARENT_TAG` = имя упавшего хоста,
BFS — уровни обрабатываются рекурсивно) и при `PROBLEM` отключает их
(`status=1`, тег `DEP_PARENT_DOWN_TAG=1`), при `OK`/`RESOLVED` — включает и
удаляет тег. Включая хост, скрипт вызывает `manage_dependent_items.pl` с
аргументом `OK`, чтобы вернуть отключённые items.

Статус берётся строго из `{EVENT.STATUS}`: если пришло что-то отличное от
`PROBLEM`, `OK`, `RESOLVED`, скрипт ничего не меняет и завершается с ошибкой.

### manage_dependent_items.{sh,pl}

Отключает включённые items хоста (`status=0` → `1`), кроме тех, что попадают под
`ITEMS_ICMP_SKIP_PATTERN`, и сохраняет список отключённого в
`$ITEMS_STATE_DIR/host_<hostid>.json`. При восстановлении включает ровно те items
из файла и удаляет файл. Дополнительно проставляет на хосте
`ITEMS_HOST_DOWN_TAG=1|0` — по этому тегу можно строить триггеры/условия действий.

Работает только с хостами, у которых есть item `ITEMS_ICMP_ITEM_NAME`: считается,
что это хосты из «управляемой» части мониторинга.

### restart_port_snmp.pl

Перезагружает порт коммутатора, к которому подключено устройство (`{HOST.IP}` из
alert): выключает POE и гасит порт, ждёт `RESTART_PORT_SLEEP`, включает обратно.
Данные о коммутаторе и порте берутся из БД Eye через `eyelib`
(`/opt/Eye/scripts`), поэтому скрипт требует этот пакет и доступ к его БД.

## Настройка в Zabbix

1. **Alert scripts** → создать media type типа `Script`:
   * `Script name`: `manage_dependent_hosts.sh`
   * Parameters: `{HOST.NAME}` и `{EVENT.STATUS}` (порядок важен).
2. В action (Troubling operations / Recovery operations) выбрать этот media type:
   `PROBLEM` → отключение зависимых, `OK`/`RESOLVED` → включение.
3. Для перезагрузки порта — media type `restart_port_snmp.pl` с параметром
   `{HOST.IP}`.

## troubleshoot

* `Common config not found` (perl) / `config not found` (bash) — нет
  `/etc/zabbix/alertscripts.conf`, либо пользователь zabbix не может его прочитать
  (`chmod 600` требует группы `zabbix`);
* `required key '...' is missing` — конфиг старше скриптов, допишите ключ из
  таблицы выше;
* `HTTP Error: 412` — неверный токен/`ZABBIX_URL`;
* `HTTP Error: 599 ... Could not connect` — сервер недоступен, проверьте URL и TLS;
* в логе пусто, а в `PREFIX_skipped.log` записи — такой запуск уже выполняется.
