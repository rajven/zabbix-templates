#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($RealBin);
use lib "$RealBin/lib";
use File::Path qw(make_path);
use AlertScripts::Common;

# All settings live in the shared config: /etc/zabbix/alertscripts.conf
as_init('manage_dependent_items');

# Item name to check for ICMP monitoring presence on the host
my $ICMP_ITEM_NAME = as_conf('ITEMS_ICMP_ITEM_NAME');

# Regular expression to skip all ICMP items during processing
my $ICMP_SKIP_RE = as_conf('ITEMS_ICMP_SKIP_PATTERN');
my $ICMP_SKIP_PATTERN = qr/$ICMP_SKIP_RE/i;

# Directory to store lists of disabled items
my $STATE_DIR = as_conf('ITEMS_STATE_DIR');

# Host tag that marks the host itself as down
my $HOST_DOWN_TAG = as_conf('ITEMS_HOST_DOWN_TAG');

# Create the directory if it doesn't exist
unless (-d $STATE_DIR) {
    make_path($STATE_DIR) or do {
        log_err("Cannot create directory $STATE_DIR: $!");
        die "Cannot create directory $STATE_DIR: $!\n";
    };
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

# === UPDATING THE "HOST DOWN" TAG FOR THE HOST ===
log_info("Updating $HOST_DOWN_TAG tag for host '$host_name' (ID: $hostid)...");

my @current_tags = @{ $host_res->[0]->{tags} || [] };

# Remove the old tag and clean up service fields (automatic, etc.)
my @clean_tags = map {
    { tag => $_->{tag}, value => $_->{value} // '' }
} grep { $_->{tag} ne $HOST_DOWN_TAG } @current_tags;

# Add the tag with value 1 (PROBLEM) or 0 (OK)
my $host_down_value = $new_status; # 1 for PROBLEM, 0 for OK
push @clean_tags, { tag => $HOST_DOWN_TAG, value => "$host_down_value" };

eval {
    zabbix_api("host.update", {
        hostid => $hostid,
        tags   => \@clean_tags
    });
    log_info("  -> Updated $HOST_DOWN_TAG=$host_down_value for host: $host_name");
};

if ($@) {
    log_warn("  -> FAILED to update $HOST_DOWN_TAG tag for host: $host_name. Error: $@");
    log_info("Continuing with items processing...");
}

# Path to the state file for this host
my $state_file = "$STATE_DIR/host_${hostid}.json";
log_debug("Host: $host_name (ID: $hostid), status: " . ($new_status ? 'PROBLEM' : 'OK') . ", state: $state_file");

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
        print $fh as_json_encode(\@disabled_items);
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

    my $disabled_items = as_json_decode($json_content);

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
