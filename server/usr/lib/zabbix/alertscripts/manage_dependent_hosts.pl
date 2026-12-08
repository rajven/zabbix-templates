#!/usr/bin/env perl
use strict;
use warnings;
use HTTP::Tiny;
use JSON;
use Sys::Syslog qw(:standard :macros);

# ================= SETTINGS =================
my $ZABBIX_URL = "https://zabbix.example.com/api_jsonrpc.php";

# Zabbix API token
my $API_TOKEN = "TOKEN";

# Path to the item management script.
my $ITEMS_SCRIPT_PATH = "/usr/lib/zabbix/alertscripts/manage_dependent_items.pl";

# =============================================

# Initialize syslog (using local0 facility, you can change it to 'user' or another if needed)
openlog('manage_dependent_hosts', 'ndelay,pid', 'local0');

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
            tag      => "parent",
            value    => $root_hostname,
            operator => 0
        }
    ]
};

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
                tag      => "parent",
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

    # Check if the host has the parent_down tag
    my $has_parent_down = grep { $_->{tag} eq 'parent_down' } @current_tags;

    # IF we are trying to ENABLE the host (OK), but it doesn't have the parent_down tag -> SKIP
    if ($new_status == 0 && !$has_parent_down) {
        log_info("  -> SKIPPED host: $hostname (ID: $hostid). No 'parent_down' tag found.");
        next;
    }

    # STEP A: Remove the parent_down tag and clean tags from the 'automatic' service field
    my @clean_tags = map {
        { tag => $_->{tag}, value => $_->{value} // '' }
    } grep { $_->{tag} ne 'parent_down' } @current_tags;

    # STEP B: If we are DISABLING the host (PROBLEM), add the parent_down=1 tag
    if ($new_status == 1) {
        push @clean_tags, { tag => 'parent_down', value => '1' };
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
            log_info("  -> DISABLED host: $hostname (ID: $hostid) [added parent_down=1]");
        } else {
            log_info("  -> ENABLED host: $hostname (ID: $hostid) [removed parent_down]");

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
                log_warn("  -> Please update \$ITEMS_SCRIPT_PATH in this script or make the file executable.");
            }
        }
    };

    if ($@) {
        log_err("  -> FAILED to update host: $hostname (ID: $hostid). Error: $@");
    }
}

log_info("Done.");
closelog();
