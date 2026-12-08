#!/usr/bin/perl
use strict;
use warnings;
use Net::Telnet;
use JSON;

my $TIMEOUT = 30;
$SIG{ALRM} = sub { print '{"data":[]}'; exit 0; };
alarm($TIMEOUT);

my $ip       = $ARGV[0] || exit 1;
my $login    = $ARGV[1] || 'admin';
my $password = $ARGV[2] || 'password';

my $ROUTER_PROMPT = qr/[-\w]+\#.$/;
my @cfg;

eval {
    my $t = Net::Telnet->new(Timeout => 30, Port => 23, Prompt => "/$ROUTER_PROMPT/");
    $t->open($ip);
    $t->waitfor('/login\:/');
    $t->print($login);
    $t->waitfor('/Password\:/');
    $t->print($password);
    $t->waitfor('/[#>\?]/');
    $t->errmode('return');
    push(@cfg, $t->cmd('cat /etc/board.info'));
    push(@cfg, $t->cmd('grep 1 /proc/analog/enabled*'));
    push(@cfg, $t->cmd('cat /etc/persistent/cfg/config_file'));
    $t->close();
};
print '{"data":[]}' and exit 0 if $@;

my ($board_type) = grep(/board.name/, @cfg);
$board_type = ($board_type && $board_type =~ /=(.*)/) ? $1 : '';

my @sensors;
if ($board_type =~ /mPort/i) {
    foreach my $line (grep(/enabled/, @cfg)) {
        my ($index) = $line =~ /enabled(\d):1/ or next;
        my $sens_id = $index - 1;

        my ($label) = grep(/AI\.$sens_id\.label=/, @cfg);
        next unless defined $label;
        my ($name) = $label =~ /label=(.*)/;
        next unless defined $name && $name ne '';

        my ($tag_line) = grep(/AI\.$sens_id\.analog_tag=/, @cfg);
        my $tag = ($tag_line && $tag_line =~ /analog_tag=(.*)/) ? $1 : '';
        my $type = ($tag =~ /hum/i || $name =~ /HUM/i) ? 'hum' : 'temp';

        my ($units, $mult, $offset) = ($type eq 'hum')
            ? ('%', 50, 0)
            : ("\x{00B0}C", 30, -10);

        push @sensors, {
            '{#SENSORINDEX}' => $index,
            '{#SENSORNAME}'  => $name,
            '{#SENSORTYPE}'  => $type,
            '{#UNITS}'       => $units,
            '{#MULTIPLIER}'  => $mult,
            '{#OFFSET}'      => $offset,
        };
    }
}

print JSON::to_json({ data => \@sensors }, { utf8 => 1, canonical => 1 });
