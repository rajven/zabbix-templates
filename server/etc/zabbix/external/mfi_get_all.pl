#!/usr/bin/perl
use strict;
use warnings;
use Net::Telnet;
use JSON;

my $TIMEOUT = 30;
$SIG{ALRM} = sub { print '{}'; exit 0; };
alarm($TIMEOUT);

my $ip       = $ARGV[0] || exit 1;
my $login    = $ARGV[1] || 'admin';
my $password = $ARGV[2] || 'password';

my $ROUTER_PROMPT = qr/[-\w]+\#.$/;
my %values;

eval {
    my $t = Net::Telnet->new(Timeout => 30, Port => 23, Prompt => "/$ROUTER_PROMPT/");
    $t->open($ip);
    $t->waitfor('/login\:/');
    $t->print($login);
    $t->waitfor('/Password\:/');
    $t->print($password);
    $t->waitfor('/[#>\?]/');
    $t->errmode('return');

    # какие датчики включены
    my @enabled = $t->cmd('grep 1 /proc/analog/enabled*');
    my @idx;
    foreach my $line (@enabled) {
        push @idx, $1 if $line =~ /enabled(\d):1/;
    }

    # значения УЖЕ в °C и % (прошивка применила AI.N.conversion)
    foreach my $i (@idx) {
        my @out = $t->cmd("cat /proc/analog/value$i");
        if (@out && defined $out[0] && $out[0] =~ /(-?[\d.]+)/) {
            $values{$i} = $1 + 0;
        }
    }
    $t->close();
};

print to_json(\%values, { utf8 => 1, canonical => 1 });
