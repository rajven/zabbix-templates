#!/bin/bash
#
# Wrapper for the Zabbix alert media type: starts manage_dependent_items.pl
# in the background (asynchronously) so that the alert does not wait until
# all items of the host have been disabled or enabled.
#
# Media type arguments: {HOST.NAME} {EVENT.STATUS}
#
# Logs, locks and the script directory come from the shared config:
# /etc/zabbix/alertscripts.conf (keys ITEMS_*, ALERT_*)
#
# shellcheck source=./lib/alertscripts.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib/alertscripts.sh"

as_load_conf || exit 1
as_run_async "$(as_conf ITEMS_RUN_PREFIX)" manage_dependent_items.pl "$@"
