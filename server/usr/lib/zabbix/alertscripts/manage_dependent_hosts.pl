#!/usr/bin/env perl
use strict;
use warnings;
use FindBin qw($RealBin);
use lib "$RealBin/lib";
use AlertScripts::Common;

# All settings live in the shared config: /etc/zabbix/alertscripts.conf
as_init('manage_dependent_hosts');

my $PARENT_TAG      = as_conf('DEP_PARENT_TAG');
my $PARENT_DOWN_TAG = as_conf('DEP_PARENT_DOWN_TAG');

# Item management script; empty value in the config means "next to this script"
my $ITEMS_SCRIPT_PATH = as_conf('HOSTS_ITEMS_SCRIPT', '') || as_dir() . "/manage_dependent_items.pl";

# Check arguments
unless (@ARGV == 2) {
    my $msg = "Usage: manage_dependent_hosts.pl <hostname> <event_status>\nExample: manage_dependent_hosts.pl server01 PROBLEM";
    log_err($msg);
    exit 1;
}

my $root_hostname = $ARGV[0];
my $event_status  = $ARGV[1];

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

# 1. Find immediate "children" of the root host
my $search_params = {
    output     => ["hostid", "host"],
    selectTags => "extend",
    tags       => [
        {
            tag      => $PARENT_TAG,
            value    => $root_hostname,
            operator => 0
        }
    ]
};

log_debug("Looking for hosts with tag $PARENT_TAG=$root_hostname");
my $immediate_children = zabbix_api("host.get", $search_params);

unless (@$immediate_children) {
    log_info("No dependent hosts found for parent: $root_hostname");
    exit 0;
}

# 2. Dependency graph traversal (BFS)
my %seen;
my @queue;
my @all_targets;

foreach my $child (@$immediate_children) {
    push @queue, $child->{host};
    push @all_targets, $child;
    $seen{$child->{host}} = 1;
}

while (my $current_parent_name = shift @queue) {
    my $child_search = {
        output     => ["hostid", "host"],
        selectTags => "extend",
        tags       => [
            {
                tag      => $PARENT_TAG,
                value    => $current_parent_name,
                operator => 0
            }
        ]
    };

    my $children = eval { zabbix_api("host.get", $child_search) };

    if ($@) {
        log_warn("Failed to get children for '$current_parent_name': $@");
        next;
    }

    foreach my $child (@$children) {
        unless ($seen{$child->{host}}) {
            $seen{$child->{host}} = 1;
            push @queue, $child->{host};
            push @all_targets, $child;
        }
    }
}

# 3. Bulk update of status and tags
log_info("Found " . scalar(@all_targets) . " dependent host(s) in total (including nested levels).");

my $action_text = ($new_status == 1) ? "Disabling" : "Enabling";
log_info("Starting $action_text...");

foreach my $target (@all_targets) {
    my $hostid   = $target->{hostid};
    my $hostname = $target->{host};
    my @current_tags = @{ $target->{tags} || [] };

    # Check if the host has the "parent down" tag
    my $has_parent_down = grep { $_->{tag} eq $PARENT_DOWN_TAG } @current_tags;

    # IF we are trying to ENABLE the host (OK), but it doesn't have that tag -> SKIP
    if ($new_status == 0 && !$has_parent_down) {
        log_info("  -> SKIPPED host: $hostname (ID: $hostid). No '$PARENT_DOWN_TAG' tag found.");
        next;
    }

    # STEP A: Remove the "parent down" tag and clean tags from the 'automatic' service field
    my @clean_tags = map {
        { tag => $_->{tag}, value => $_->{value} // '' }
    } grep { $_->{tag} ne $PARENT_DOWN_TAG } @current_tags;

    # STEP B: If we are DISABLING the host (PROBLEM), add the "parent down" tag
    if ($new_status == 1) {
        push @clean_tags, { tag => $PARENT_DOWN_TAG, value => '1' };
    }

    my $update_params = {
        hostid => $hostid,
        status => $new_status,
        tags   => \@clean_tags,
    };

    eval {
        # 1. Update the host's status
        zabbix_api("host.update", $update_params);

        if ($new_status == 1) {
            log_info("  -> DISABLED host: $hostname (ID: $hostid) [added $PARENT_DOWN_TAG=1]");
        } else {
            log_info("  -> ENABLED host: $hostname (ID: $hostid) [removed $PARENT_DOWN_TAG]");

            # 2. CALL THE SCRIPT TO ENABLE ITEMS
            # We call manage_dependent_items.pl with arguments: <hostname> OK
            # It will check for the JSON file and only re-enable what it previously disabled
            if (-x $ITEMS_SCRIPT_PATH) {
                log_info("  -> Triggering item re-enablement for $hostname...");

                # Passing arguments as an array to system() is safe against shell injection
                my $exit_code = system($ITEMS_SCRIPT_PATH, $hostname, "OK");

                if ($exit_code == 0) {
                    log_info("  -> Items script completed successfully for $hostname.");
                } else {
                    # 8-bit right shift is needed to get the actual exit code from system()
                    my $real_code = $exit_code >> 8;
                    log_warn("  -> Items script failed for $hostname (exit code: $real_code).");
                }
            } else {
                log_warn("  -> Items script not found or not executable at '$ITEMS_SCRIPT_PATH'.");
                log_warn("  -> Please set HOSTS_ITEMS_SCRIPT in alertscripts.conf or make the file executable.");
            }
        }
    };

    if ($@) {
        log_err("  -> FAILED to update host: $hostname (ID: $hostid). Error: $@");
    }
}

log_info("Done.");
