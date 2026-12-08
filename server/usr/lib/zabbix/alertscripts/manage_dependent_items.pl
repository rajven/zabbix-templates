#!/usr/bin/env perl
use strict;
use warnings;
use HTTP::Tiny;
use JSON;
use File::Path qw(make_path);
use Sys::Syslog qw(:standard :macros);

# ================= SETTINGS =================
my $ZABBIX_URL = "https://zabbix.example.com/api_jsonrpc.php";

# Zabbix API token
my $API_TOKEN = "TOKEN";

# Item name to check for ICMP monitoring presence on the host
my $ICMP_ITEM_NAME = "ICMP ping";

# Regular expression to skip all ICMP items during processing
my $ICMP_SKIP_PATTERN = qr/^ICMP/i;

# Directory to store lists of disabled items
my $STATE_DIR = "/var/lib/zabbix/disabled_items";
# =============================================

# Initialize syslog
openlog('manage_dependent_items', 'ndelay,pid', 'local0');

# Logging helper functions
sub log_info {
    my ($msg) = @_;
    chomp $msg;
    print "$msg\n";
    syslog('info', '%s', $msg);
}

sub log_warn {
    my ($msg) = @_;
    chomp $msg;
    print STDERR "$msg\n";
    syslog('warning', '%s', $msg);
}

sub log_err {
    my ($msg) = @_;
    chomp $msg;
    print STDERR "$msg\n";
    syslog('err', '%s', $msg);
}

# Create the directory if it doesn't exist
unless (-d $STATE_DIR) {
    make_path($STATE_DIR) or do {
        my $err = "Cannot create directory $STATE_DIR: $!";
        log_err($err);
        die "$err\n";
    };
}

my $http = HTTP::Tiny->new(
    verify_SSL => 0,
    default_headers => {
        'Content-Type'  => 'application/json-rpc',
        'Authorization' => "Bearer $API_TOKEN",
    }
);

sub zabbix_api {
    my ($method, $params) = @_;

    my $payload = {
        jsonrpc => "2.0",
        method  => $method,
        params  => $params,
        id      => 1,
    };

    my $json_data = encode_json($payload);

    my $response = $http->post($ZABBIX_URL, {
        content => $json_data
    });

    unless ($response->{success}) {
        my $err = "HTTP Error: $response->{status} - $response->{reason}\nDetails: $response->{content}";
        log_err($err);
        die "$err\n";
    }

    my $result = decode_json($response->{content});

    if (exists $result->{error}) {
        my $err_msg = $result->{error}->{message} || 'Unknown error';
        my $err_data = $result->{error}->{data} || 'No details';
        my $err = "API Error: $err_msg - $err_data";
        log_err($err);
        die "$err\n";
    }

    return $result->{result};
}

# Check arguments
unless (@ARGV == 2) {
    my $msg = "Usage: manage_dependent_items.pl <hostname> <event_status>\nExample: manage_dependent_items.pl server01 PROBLEM";
    log_err($msg);
    exit 1;
}

my $hostname     = $ARGV[0];
my $event_status = $ARGV[1];

# Explicit event status check - fail-safe approach
# Remove any accidental leading/trailing whitespace just in case
$event_status =~ s/^\s+|\s+$//g;

my $new_status;
if ($event_status =~ /^(OK|RESOLVED)$/i) {
    $new_status = 0;   # enable
} elsif ($event_status =~ /^PROBLEM$/i) {
    $new_status = 1;   # disable
} else {
    my $msg = "ERROR: Unknown event status '$event_status'. Expected exactly 'PROBLEM', 'OK' or 'RESOLVED'.\nDoing nothing to avoid unintended changes.";
    log_err($msg);
    exit 1;
}

# 0. Find hostid by hostname and retrieve its tags
my $host_res = zabbix_api("host.get", {
    output     => ["hostid", "host"],
    selectTags => "extend",
    filter     => { host => $hostname }
});

unless (@$host_res) {
    my $msg = "Host '$hostname' not found in Zabbix.";
    log_err($msg);
    exit 1;
}

my $hostid = $host_res->[0]->{hostid};
my $host_name = $host_res->[0]->{host};

# === UPDATING host_down TAG FOR THE HOST ===
log_info("Updating host_down tag for host '$host_name' (ID: $hostid)...");

my @current_tags = @{ $host_res->[0]->{tags} || [] };

# Remove the old host_down tag and clean up service fields (automatic, etc.)
my @clean_tags = map {
    { tag => $_->{tag}, value => $_->{value} // '' }
} grep { $_->{tag} ne 'host_down' } @current_tags;

# Add the new host_down tag with value 1 (PROBLEM) or 0 (OK)
my $host_down_value = $new_status; # 1 for PROBLEM, 0 for OK
push @clean_tags, { tag => 'host_down', value => "$host_down_value" };

eval {
    zabbix_api("host.update", {
        hostid => $hostid,
        tags   => \@clean_tags
    });
    log_info("  -> Updated host_down=$host_down_value for host: $host_name");
};

if ($@) {
    log_warn("  -> FAILED to update host_down tag for host: $host_name. Error: $@");
    log_info("Continuing with items processing...");
}

# Path to the state file for this host
my $state_file = "$STATE_DIR/host_${hostid}.json";

# 1. Check for the presence of the "ICMP ping" item on this host
my $icmp_check = zabbix_api("item.get", {
    hostids => $hostid,
    filter  => { name => $ICMP_ITEM_NAME }
});

unless (@$icmp_check) {
    log_info("No '$ICMP_ITEM_NAME' item found on host '$hostname'. Doing nothing for items.");
    exit 0;
}

log_info("Found '$ICMP_ITEM_NAME'. Proceeding with items processing...");

# 2. Process items based on status
if ($new_status == 1) {
    # === PROBLEM: Disable active items, except ICMP ===
    log_info("Searching for active items to disable...");

    my $items = zabbix_api("item.get", {
        hostids => $hostid,
        filter  => { status => 0 } # 0 = enabled (active)
    });

    my @disabled_items;
    my $disabled_count = 0;
    my $skipped_icmp_count = 0;

    foreach my $item (@$items) {
        # Skip all ICMP checks (ICMP ping, ICMP loss, ICMP response time, etc.)
        if ($item->{name} =~ $ICMP_SKIP_PATTERN) {
            $skipped_icmp_count++;
            next;
        }

        eval {
            zabbix_api("item.update", {
                itemid => $item->{itemid},
                status => 1  # 1 = disabled
            });
            log_info("  -> DISABLED item: $item->{name} (ID: $item->{itemid})");

            # Save information about the disabled item
            push @disabled_items, {
                itemid => $item->{itemid},
                name   => $item->{name}
            };
            $disabled_count++;
        };

        if ($@) {
            log_warn("  -> FAILED to disable item: $item->{name} (ID: $item->{itemid}). Error: $@");
        }
    }

    # Save the list of disabled items to a file
    if (@disabled_items) {
        open my $fh, '>', $state_file or do {
            my $err = "Cannot write to $state_file: $!";
            log_err($err);
            die "$err\n";
        };
        print $fh encode_json(\@disabled_items);
        close $fh;
        log_info("Saved " . scalar(@disabled_items) . " disabled items to $state_file");
    }

    log_info("Total items disabled: $disabled_count");
    log_info("Skipped ICMP items: $skipped_icmp_count");

} else {
    # === OK: Re-enable items from the state file ===
    unless (-f $state_file) {
        log_info("No state file found at $state_file. Nothing to enable.");
        exit 0;
    }

    log_info("Reading disabled items from $state_file...");

    open my $fh, '<', $state_file or do {
        my $err = "Cannot read $state_file: $!";
        log_err($err);
        die "$err\n";
    };
    my $json_content = do { local $/; <$fh> };
    close $fh;

    my $disabled_items = decode_json($json_content);

    my $enabled_count = 0;
    foreach my $item_info (@$disabled_items) {
        my $itemid = $item_info->{itemid};
        my $name   = $item_info->{name};

        eval {
            zabbix_api("item.update", {
                itemid => $itemid,
                status => 0  # 0 = enabled
            });
            log_info("  -> ENABLED item: $name (ID: $itemid)");
            $enabled_count++;
        };

        if ($@) {
            log_warn("  -> FAILED to enable item: $name (ID: $itemid). Error: $@");
        }
    }

    # Remove the state file after successful enabling
    unlink $state_file or do {
        my $msg = "Cannot delete $state_file: $!";
        log_warn($msg);
        warn "$msg\n";
    };
    log_info("Removed state file $state_file");

    log_info("Total items enabled: $enabled_count");
}

log_info("Done.");
closelog();
