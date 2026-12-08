#!/usr/bin/perl

#
# Copyright (C) Roman Dmitriev, rnd@rajven.ru
#

use utf8;
use open ":encoding(utf8)";
use FindBin '$Bin';
use warnings;
use Encode;
no warnings 'utf8';
use strict;
use Time::Local;
use FileHandle;
use Data::Dumper;
use Net::SNMP qw(:snmp);
use lib "$Bin/lib";
use AlertScripts::Common;
use lib "/opt/Eye/scripts";
use eyelib::config;
use eyelib::main;
use eyelib::logconfig;
use eyelib::net_utils;
use eyelib::database;
use eyelib::common;
use eyelib::snmp;

# All settings live in the shared config: /etc/zabbix/alertscripts.conf
as_init('restart_port');

# Wait for the interface to come up
my $sleep_time = as_conf('RESTART_PORT_SLEEP');

my $admin_status_oid = as_conf('RESTART_PORT_ADMIN_OID');
my $default_poe_oid  = as_conf('RESTART_PORT_POE_OID_DEFAULT');

# POE admin status values
my $poe_enabled_value  = as_conf('RESTART_PORT_POE_VALUE_ON');
my $poe_disabled_value = as_conf('RESTART_PORT_POE_VALUE_OFF');

$| = 1;

exit if (!$ARGV[0]);

my $HOST_IP = $ARGV[0];

my $IP_ATON = StrToIp($HOST_IP);

my $auth_rec = get_record_sql($dbh, 'SELECT * FROM user_auth WHERE deleted=0 and ip_int=?', $IP_ATON);
if (!$auth_rec) {
    log_err("Record with IP $HOST_IP not found! Exiting.");
    exit;
}

my $auth_id = $auth_rec->{id};
my $auth_name = $auth_rec->{dns_name};

my $auth_ident = $HOST_IP;
if ($auth_name) { $auth_ident = $auth_name . "[" . $HOST_IP . "]"; }

my $d_sql = "
    SELECT
        D.id, D.ip, D.device_name, D.vendor_id, D.device_model_id,
        DP.port, DP.snmp_index
    FROM devices D
    INNER JOIN device_ports DP ON D.id = DP.device_id
    INNER JOIN connections C   ON DP.id = C.port_id
    WHERE
        D.snmp_version > 0
        AND C.auth_id = ?
        AND DP.uplink = 0
";

my $dev_port = get_record_sql($dbh, $d_sql, $auth_id);

if (!$dev_port) {
    log_err("Connection for $HOST_IP not found! Exiting.");
    exit;
}

my $switch = get_record_sql($dbh, 'SELECT * FROM devices WHERE id=?', $dev_port->{id});

if (!$switch) {
    log_err("Switch for $HOST_IP not found! Exiting.");
    exit;
}

setCommunity($switch);

my $ip           = $dev_port->{ip};
my $model_id     = $dev_port->{device_model_id};
my $model_rec    = get_record_sql($dbh, 'SELECT model_name FROM device_models WHERE id=?', $model_id);
my $model        = $model_rec ? $model_rec->{model_name} : 'Unknown';
my $port         = $dev_port->{port};
my $vendor_id    = $dev_port->{vendor_id};
my $snmp_index   = $dev_port->{snmp_index};
my $device_name  = $dev_port->{device_name};

log_warn("Restart $auth_ident at $device_name ($model $ip) [$port] request found. Trying...");

my $poe_oid;
my $admin_oid;

my $ret;

# ================= PORT STATE =================

# Default OID
# $admin_oid = $admin_status_oid . $port;
$admin_oid = $admin_status_oid . $snmp_index;

# ==================== POE =====================

# RESTART_PORT_POE_OID_<vendor_id> from the config, the default OID otherwise
$poe_oid = (as_conf("RESTART_PORT_POE_OID_$vendor_id", '') || $default_poe_oid) . $snmp_index;

# =================== ACTION ===================

log_debug("POE OID: $poe_oid");
log_debug("Admin OID: $admin_oid");

if ($poe_oid) {
    $ret = snmp_set_int($ip, $poe_oid, $poe_disabled_value, $switch->{snmp});
    log_info("Trying to disable POE at port $port.");
    log_debug("Sending to OID: $poe_oid value: $poe_disabled_value");
}

if ($admin_oid) {
    $ret = snmp_set_int($ip, $admin_oid, $poe_disabled_value, $switch->{snmp});
    log_info("Trying to shutdown port $port.");
    log_debug("Sending to OID: $admin_oid value: $poe_disabled_value");
}

sleep($sleep_time);

if ($admin_oid) {
    $ret = snmp_set_int($ip, $admin_oid, $poe_enabled_value, $switch->{snmp});
    log_info("Enabling port $port.");
    log_debug("Sending to OID: $admin_oid value: $poe_enabled_value");
}

if ($poe_oid) {
    $ret = snmp_set_int($ip, $poe_oid, $poe_enabled_value, $switch->{snmp});
    log_info("Bringing up port $port.");
    log_debug("Sending to OID: $poe_oid value: $poe_enabled_value");
}

log_info("Done!");

exit;
