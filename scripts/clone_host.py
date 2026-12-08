#!/usr/bin/env python3
import json
import sys
import urllib.request

ZABBIX_URL = "https://zabbix.example.com/api_jsonrpc.php"
#zabbix key
API_TOKEN = "TOKEN"

def api_request(method, params, auth=None):
    payload = {
        "jsonrpc": "2.0",
        "method": method,
        "params": params,
        "id": 1,
    }
    if auth:
        payload["auth"] = auth
    req = urllib.request.Request(
        ZABBIX_URL,
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json-rpc",
            **({"Authorization": f"Bearer {API_TOKEN}"} if API_TOKEN else {}),
        },
    )
    with urllib.request.urlopen(req) as resp:
        result = json.loads(resp.read())
    if "error" in result:
        raise RuntimeError(f"API error: {result['error']}")
    return result["result"]


def clone_host(source_host_id, new_host_name, new_host_ip, new_description=None):
    # 1. Читаем исходный хост со всеми связями
    src = api_request("host.get", {
        "hostids": source_host_id,
        "selectInterfaces": "extend",
        "selectMacros": "extend",
        "selectTags": "extend",
        "selectTemplates": "extend",
        "selectHostGroups": "extend",
        "selectInventory": "extend",
    })
    if not src:
        raise RuntimeError(f"Host {source_host_id} not found")
    src = src[0]
    
    # Если templates нет в ответе, получаем отдельно
    if "templates" not in src:
        templates = api_request("template.get", {
            "hostids": source_host_id,
            "output": ["templateid"]
        })
        src["templates"] = templates

    # 2. Собираем данные для нового хоста
    # Устанавливаем description: если передан новый - используем его, иначе копируем из исходного
    description = new_description if new_description is not None else src.get("description", "")
    
    new_host = {
        "host": new_host_name,
        "description": description,
        "status": int(src.get("status", 0)),  # Приводим к int
        "inventory_mode": int(src.get("inventory_mode", -1)),  # Приводим к int

        "groups": [{"groupid": g["groupid"]} for g in src["hostgroups"]],

        "templates": [{"templateid": t["templateid"]} for t in src.get("templates", [])],

        "macros": [
            {
                "macro": m["macro"],
                "value": m["value"],
                "type": int(m.get("type", 0)),  # Приводим к int
                "description": m.get("description", ""),
            }
            for m in src.get("macros", [])
        ],

        "tags": [
            {"tag": t["tag"], "value": t["value"]}
            for t in src.get("tags", [])
        ],
    }

    # 3. Копируем интерфейсы
    interfaces = []
    for iface in src.get("interfaces", []):
        new_iface = {
            "type": int(iface["type"]),
            "main": int(iface["main"]),
            "useip": int(iface["useip"]),
            "ip": iface["ip"],
            "dns": iface.get("dns", ""),
            "port": iface["port"],
        }
        
        # Для SNMP обязательно нужны details
        if int(iface["type"]) == 2:
            details = iface.get("details", {})
            # Убеждаемся, что есть основные параметры SNMP
            snmp_details = {
                "version": details.get("version", 2),
                "community": details.get("community", "public"),
                "bulk": details.get("bulk", 1),
            }
            # Добавляем дополнительные параметры, если есть
            for key in ["securityname", "securitylevel", "authpassphrase", 
                       "privpassphrase", "authprotocol", "privprotocol", "contextname"]:
                if key in details:
                    snmp_details[key] = details[key]
            new_iface["details"] = snmp_details
        
        interfaces.append(new_iface)
    new_host["interfaces"] = interfaces

    # Меняем IP на основном интерфейсе
    for iface in new_host["interfaces"]:
        if iface["main"] == 1:
            iface["ip"] = new_host_ip

    # 4. Копируем инвентарь, если включён
    if src.get("inventory_mode") in (0, 1) and src.get("inventory"):
        new_host["inventory"] = src["inventory"]

    # 5. Создаём новый хост
    result = api_request("host.create", new_host)
    print(f"Created host: {new_host_name}, hostid={result['hostids'][0]}")
    if description:
        print(f"Description: {description}")
    return result


if __name__ == "__main__":
    if len(sys.argv) < 4:
        print("Usage: python3 clone_host.py <source_host_id> <new_host_name> <new_host_ip> [description]")
        print("  description - optional, if not provided, copies from source host")
        sys.exit(1)
    
    description = sys.argv[4] if len(sys.argv) > 4 else None
    
    clone_host(
        source_host_id=sys.argv[1],
        new_host_name=sys.argv[2],
        new_host_ip=sys.argv[3],
        new_description=description,
    )
