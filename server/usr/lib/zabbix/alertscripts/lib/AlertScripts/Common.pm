package AlertScripts::Common;
#
# General part of the alert scripts in /usr/lib/zabbix/alertscripts:
# shared config (alertscripts.conf), syslog logging and the Zabbix API client.
#
#   use FindBin qw($RealBin);
#   use lib "$RealBin/lib";
#   use AlertScripts::Common;
#
#   as_init('manage_dependent_hosts');
#   log_info("hello");
#   my $hosts = zabbix_api('host.get', { output => ['hostid'] });
#
# Config lookup order: $ENV{ALERTSCRIPTS_CONF}, /etc/zabbix/alertscripts.conf,
# alertscripts.conf next to the scripts. Values from the environment override
# the file, so the API token can be passed without storing it on disk.
#
# Copyright (C) Roman Dmitriev, rnd@rajven.ru
#

use strict;
use warnings;

use Exporter 'import';
use File::Basename qw(dirname);
use HTTP::Tiny;
use Sys::Syslog qw(:standard :macros);

our $VERSION = '1.0';

our @EXPORT = qw(
    as_init as_conf as_conf_bool as_dir
    log_debug log_info log_warn log_err
    zabbix_api as_json_encode as_json_decode
);

# JSON backend: JSON.pm if installed, core JSON::PP otherwise
my $JSON;
if (eval { require JSON; 1 }) {
    $JSON = JSON->new->utf8->canonical;
} else {
    require JSON::PP;
    $JSON = JSON::PP->new->utf8->canonical;
}

# /usr/lib/zabbix/alertscripts — the directory the scripts live in
# .../alertscripts/lib/AlertScripts/Common.pm -> .../alertscripts
my $BASE_DIR = dirname(dirname(dirname(__FILE__)));

my %CONF;
my $CONF_PATH;
my $TAG = 'alertscripts';
my $DEBUG = 0;
my $HTTP;
my $SYSLOG_OPENED = 0;

# Fallbacks for keys that make sense even without a config file
my %DEFAULT = (
    SYSLOG_FACILITY      => 'local0',
    ZABBIX_API_TIMEOUT   => 30,
    ZABBIX_API_SSL_VERIFY => 0,
    ALERT_LOG_DIR        => '/var/log/zabbix/externalscripts',
    ALERT_LOG_RETENTION  => 1,
    ALERT_RUN_DIR        => '/tmp/alertscripts',
    ALERT_DEBUG          => 0,
);

# ============================ config ============================

sub _find_conf {
    return $CONF_PATH if defined $CONF_PATH;
    for my $candidate ($ENV{ALERTSCRIPTS_CONF},
                       '/etc/zabbix/alertscripts.conf',
                       "$BASE_DIR/alertscripts.conf") {
        next unless $candidate && -r $candidate;
        return $CONF_PATH = $candidate;
    }
    return $CONF_PATH = '';
}

sub _load_conf {
    my $path = _find_conf();
    unless ($path) {
        die "Common config not found. Checked \$ALERTSCRIPTS_CONF, "
          . "/etc/zabbix/alertscripts.conf and $BASE_DIR/alertscripts.conf\n";
    }

    open my $fh, '<', $path or die "Cannot read config $path: $!\n";
    while (my $line = <$fh>) {
        $line =~ s/\r?\n\z//;
        next if $line =~ /^\s*(#|$)/;
        next unless $line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$/;
        my ($key, $value) = ($1, $2);
        $value =~ s/\A\s+//; $value =~ s/\s+\z//;
        $value =~ s/\A(["'])(.*)\1\z/$2/;
        $CONF{$key} = $value;
    }
    close $fh;
}

# as_conf(KEY) — required key, dies if it is missing.
# as_conf(KEY, fallback) — optional key.
# Environment always wins over the config file.
sub as_conf {
    my ($key, $fallback) = @_;
    _load_conf() unless %CONF;

    my $value = defined $ENV{$key} && length $ENV{$key} ? $ENV{$key} : $CONF{$key};
    $value = $DEFAULT{$key} unless defined $value && length $value;

    unless (defined $value && length $value) {
        return $fallback if @_ >= 2;
        my $where = _find_conf() || 'config';
        die "Required config key '$key' is missing from $where\n";
    }
    return $value;
}

sub as_conf_bool {
    my ($key, $fallback) = @_;
    my $value = as_conf($key, $fallback);
    return ($value =~ /^(1|yes|true|on)$/i) ? 1 : 0;
}

# Directory of the alert scripts (override with ALERTSCRIPTS_DIR)
sub as_dir { as_conf('ALERTSCRIPTS_DIR', $BASE_DIR) }

# ============================ logging ============================

sub as_init {
    my ($tag) = @_;
    $TAG = $tag if $tag;

    _load_conf();

    my $debug = as_conf('ALERT_DEBUG', '0');
    $DEBUG = 1 if lc($debug) eq '1';
    $DEBUG = 1 if grep { $_ eq $TAG } split /\s*,\s*/, $debug;

    return if $SYSLOG_OPENED;
    eval {
        openlog($TAG, 'ndelay,pid', as_conf('SYSLOG_FACILITY', 'local0'));
        $SYSLOG_OPENED = 1;
    };
    return 1;
}

sub _emit {
    my ($level, $fh, $msg) = @_;
    chomp $msg;
    print {$fh} "$msg\n";
    syslog($level, '%s', $msg) if $SYSLOG_OPENED;
}

# Not printed to stdout, so it cannot pollute the log of a scheduled run
# when the caller does not redirect anything.
sub log_debug {
    my ($msg) = @_;
    return unless $DEBUG;
    chomp $msg;
    print "[DEBUG] $msg\n";
    syslog('debug', '%s', $msg) if $SYSLOG_OPENED;
}

sub log_info { _emit('info',  \*STDOUT,   $_[0]) }
sub log_warn { _emit('warning', \*STDERR, $_[0]) }
sub log_err  { _emit('err',   \*STDERR,   $_[0]) }

# ============================ Zabbix API ============================

sub _http {
    return $HTTP if $HTTP;

    my $token = as_conf('ZABBIX_API_TOKEN');
    $HTTP = HTTP::Tiny->new(
        timeout       => as_conf('ZABBIX_API_TIMEOUT', 30),
        verify_SSL    => as_conf_bool('ZABBIX_API_SSL_VERIFY', 0),
        default_headers => {
            'Content-Type'  => 'application/json-rpc',
            'Authorization' => "Bearer $token",
        },
    );
    return $HTTP;
}

# Low level request: returns the decoded "result" or dies with a message
sub zabbix_api {
    my ($method, $params) = @_;

    my $payload = $JSON->encode({
        jsonrpc => '2.0',
        method  => $method,
        params  => $params,
        id      => 1,
    });

    log_debug("API request: $method");

    my $response = _http()->post(as_conf('ZABBIX_URL'), { content => $payload });

    unless ($response->{success}) {
        die "HTTP Error: $response->{status} - $response->{reason}\n"
          . "Details: $response->{content}\n";
    }

    my $result = eval { $JSON->decode($response->{content}) };
    die "Cannot parse API response for '$method': $@\n" if $@;

    if (exists $result->{error}) {
        my $message = $result->{error}->{message} || 'Unknown error';
        my $data    = $result->{error}->{data}    || 'No details';
        die "API Error: $message - $data\n";
    }

    return $result->{result};
}

# JSON helpers for scripts that store state files
sub as_json_encode { $JSON->encode($_[0]) }
sub as_json_decode { $JSON->decode($_[0]) }

1;

__END__

=head1 NAME

AlertScripts::Common - shared config, logging and Zabbix API client
for the scripts in F{/usr/lib/zabbix/alertscripts}.

=head1 FUNCTIONS

=over 4

=item as_init(TAG)

Reads the config, enables debug (C<ALERT_DEBUG>) and opens syslog.

=item as_conf(KEY[, FALLBACK])

Config value; environment wins; without FALLBACK a missing key is an error.

=item as_conf_bool(KEY[, FALLBACK])

Same, but C<1/yes/true/on> becomes a true value.

=item as_dir([FALLBACK])

Directory of the alert scripts.

=item log_debug / log_info / log_warn / log_err

Log to stdout/stderr and to syslog.

=item zabbix_api(METHOD, PARAMS)

JSON-RPC call, returns C<result> or dies.

=item as_json_encode / as_json_decode

JSON via JSON.pm with a fallback to the core JSON::PP.

=back

=cut
