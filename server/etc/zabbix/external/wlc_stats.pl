#!/usr/bin/perl
#
# Zabbix External Check Script for Huawei WLC Client Statistics
# 
# Использование: wlc_stats.pl <host> [community] [port] [timeout]
#
# Возвращает JSON со статистикой числа клиентов на точках доступа и SSID,
# с разбивкой по 2.4G | 5G и суммарно.
#

use strict;
use warnings;
use Net::SNMP;

# --- Парсинг аргументов ---
my $host = $ARGV[0];
my $community = $ARGV[1] || 'public';
my $port      = $ARGV[2] || 161;
my $timeout   = $ARGV[3] || 5;

# --- Проверка аргументов ---
if (!$host) {
    print_json_error("Missing host argument. Usage: $0 <host> [community] [port] [timeout]");
    exit 0;
}

# --- OID из оригинального плагина Foswiki ---
my $oid_client_apid = '.1.3.6.1.4.1.2011.6.139.18.1.2.1.53';  # AP ID (числовой)
my $oid_client_hz   = '.1.3.6.1.4.1.2011.6.139.18.1.2.1.7';   # 1 = 2.4G, 2 = 5G
my $oid_client_ssid = '.1.3.6.1.4.1.2011.6.139.18.1.2.1.16';  # SSID

# --- Функция получения таблицы через get_bulk_request ---
sub get_snmp_table {
    my ($session, $base_oid) = @_;
    
    my %table;
    my $current_oid = $base_oid;
    
    # Экранируем точки в базовом OID для регулярного выражения
    my $base_oid_regex = $base_oid;
    $base_oid_regex =~ s/\./\\./g;
    
    while (1) {
        my $result = $session->get_bulk_request(
            -varbindlist    => [ $current_oid ],
            -maxrepetitions => 10,
        );
        
        unless (defined $result) {
            return scalar(keys %table) ? \%table : undef;
        }
        
        my @oids = sort keys %$result;
        my $last_oid = pop @oids;
        
        foreach my $oid (@oids) {
            if ($oid =~ /^$base_oid_regex\./) {
                $table{$oid} = $result->{$oid};
            }
        }
        
        if ($last_oid =~ /^$base_oid_regex\./) {
            $table{$last_oid} = $result->{$last_oid};
            $current_oid = $last_oid;
        } else {
            last;
        }
        
        last if (scalar(keys %$result) < 10);
    }
    
    return \%table;
}

# --- Функция вывода JSON с ошибкой ---
sub print_json_error {
    my ($message) = @_;
    my $json = "{\n";
    $json .= "  \"status\": 1,\n";
    $json .= "  \"status_msg\": \"" . escape_json_string($message) . "\"\n";
    $json .= "}\n";
    print $json;
    exit 0;
}

# --- Функция вывода JSON с успехом ---
sub print_json_success {
    my ($stats) = @_;
    
    my $json = "{\n";
    $json .= "  \"status\": 0,\n";
    $json .= "  \"status_msg\": \"OK\",\n";
    $json .= "  \"total_clients\": " . ($stats->{total_clients} || 0) . ",\n";
    $json .= "  \"total_2g\": " . ($stats->{total_24g} || 0) . ",\n";
    $json .= "  \"total_5g\": " . ($stats->{total_5g} || 0) . ",\n";
    $json .= "  \"total_unknown\": " . ($stats->{total_unknown} || 0) . ",\n";

    $json .= "  \"ssids\": {\n";
    my @ssid_keys = sort keys %{$stats->{ssids}};
    for my $i (0 .. $#ssid_keys) {
        my $ssid = $ssid_keys[$i];
        my $s = $stats->{ssids}{$ssid};
        $json .= "    \"" . escape_json_string($ssid) . "\": {\n";
        $json .= "      \"total\": " . ($s->{total} || 0) . ",\n";
        $json .= "      \"2G\": " . ($s->{'2G'} || 0) . ",\n";
        $json .= "      \"5G\": " . ($s->{'5G'} || 0) . ",\n";
        $json .= "      \"unknown\": " . ($s->{unknown} || 0) . "\n";
        $json .= "    }" . ($i == $#ssid_keys ? "" : ",") . "\n";
    }
    $json .= "  },\n";

    $json .= "  \"aps\": {\n";
    my @ap_keys = sort { $a <=> $b } keys %{$stats->{aps}};
    for my $i (0 .. $#ap_keys) {
        my $ap_id = $ap_keys[$i];
        my $a = $stats->{aps}{$ap_id};
        $json .= "    \"$ap_id\": {\n";
        $json .= "      \"total\": " . ($a->{total} || 0) . ",\n";
        $json .= "      \"2G\": " . ($a->{'2G'} || 0) . ",\n";
        $json .= "      \"5G\": " . ($a->{'5G'} || 0) . ",\n";
        $json .= "      \"unknown\": " . ($a->{unknown} || 0) . "\n";
        $json .= "    }" . ($i == $#ap_keys ? "" : ",") . "\n";
    }
    $json .= "  }\n";
    $json .= "}\n";
    
    print $json;
    exit 0;
}

# --- SNMP Сессия ---
my ($session, $error) = Net::SNMP->session(
    -hostname    => $host,
    -port        => $port,
    -community   => $community,
    -timeout     => $timeout,
    -version     => 'snmpv2c',
    -translate   => [-octetstring => 0],
    -maxmsgsize  => 65535,
);

unless (defined $session) {
    print_json_error("SNMP session failed: " . escape_json_string($error));
    exit 0;
}

# --- Получаем данные по каждому OID ---
my %data;
my @oids_to_fetch = ($oid_client_apid, $oid_client_hz, $oid_client_ssid);

foreach my $oid (@oids_to_fetch) {
    my $table = get_snmp_table($session, $oid);
    if (defined $table) {
        foreach my $key (keys %$table) {
            $data{$key} = $table->{$key};
        }
    }
}

$session->close();

# --- Проверка что мы получили хоть какие-то данные ---
if (!keys %data) {
    print_json_error("No SNMP data received from $host. Check SNMP connectivity and OIDs.");
    exit 0;
}

# --- Парсинг данных ---
my %clients;

foreach my $oid (keys %data) {
    my $value = $data{$oid};
    
    # Парсим OID: .1.3.6.1.4.1.2011.6.139.18.1.2.1.<type>.<decimal_mac>
    if ($oid =~ /^\.1\.3\.6\.1\.4\.1\.2011\.6\.139\.18\.1\.2\.1\.(\d+)\.(\d+\.\d+\.\d+\.\d+\.\d+\.\d+)$/) {
        my $type = $1;
        my $client_id = $2;  # десятичный MAC адрес
        
        if ($type == 7) {
            $clients{$client_id}->{hz} = $value;
        } elsif ($type == 16) {
            $clients{$client_id}->{ssid} = $value;
        } elsif ($type == 53) {
            $clients{$client_id}->{ap_id} = $value;
        }
    }
}

# --- Агрегация статистики ---
my %stats = (
    total_clients   => 0,
    total_24g       => 0,
    total_5g        => 0,
    total_unknown   => 0,
    ssids           => {},
    aps             => {}
);

foreach my $client_id (keys %clients) {
    my $c = $clients{$client_id};
    
    my $hz = $c->{hz} || '0';
    my $band = 'unknown';
    
    if ($hz eq '1') { 
        $band = '2G'; 
        $stats{total_24g}++;
    } elsif ($hz eq '2') { 
        $band = '5G'; 
        $stats{total_5g}++;
    } else {
        $stats{total_unknown}++;
    }
    
    my $ssid = $c->{ssid} || 'Unknown_SSID';
    my $ap_id = $c->{ap_id} || '0';
    
    $stats{total_clients}++;
    
    # Агрегация по SSID
    unless (exists $stats{ssids}{$ssid}) {
        $stats{ssids}{$ssid} = { total => 0, '2G' => 0, '5G' => 0, 'unknown' => 0 };
    }
    $stats{ssids}{$ssid}{total}++;
    $stats{ssids}{$ssid}{$band}++;
    
    # Агрегация по AP
    unless (exists $stats{aps}{$ap_id}) {
        $stats{aps}{$ap_id} = { total => 0, '2G' => 0, '5G' => 0, 'unknown' => 0 };
    }
    $stats{aps}{$ap_id}{total}++;
    $stats{aps}{$ap_id}{$band}++;
}

# --- Вывод успешного JSON ---
print_json_success(\%stats);

# --- Вспомогательные функции ---
sub escape_json_string {
    my ($str) = @_;
    return '' unless defined $str;
    $str =~ s/\\/\\\\/g;
    $str =~ s/"/\\"/g;
    $str =~ s/\n/\\n/g;
    $str =~ s/\r/\\r/g;
    $str =~ s/\t/\\t/g;
    return $str;
}
