#!/usr/bin/perl
use strict;
use warnings;
use LWP::UserAgent;
use HTTP::Request::Common;
use HTML::TableExtract;
use Encode;
use JSON;

my $TIMEOUT = 30;
$SIG{ALRM} = sub { print '{"data":[]}'; exit 0; };
alarm($TIMEOUT);

my $hostip   = $ARGV[0] || exit 1;
my $login    = $ARGV[1] // 'admin';
my $password = $ARGV[2] // '';

my $url = '/cgi-bin/projector_status.cgi?lang=e';

my %names = (
    'INTAKE AIR TEMPERATURE'     => ['INTAKE',  'Intake air'],
    'INPUT AIR TEMPERATURE'      => ['INPUT',   'Input air'],
    'OPTICS MODULE TEMPERATURE'  => ['OPTICS',  'Optics module'],
    'EXHAUST AIR TEMPERATURE'    => ['EXHAUST', 'Exhaust air'],
    'AROUND LAMP TEMPERATURE'    => ['AROUND',  'Around lamp'],
);

my $html = get_projector_content($hostip, $login, $password, $url);
print '{"data":[]}' and exit 0 unless $html;

my $te = HTML::TableExtract->new();
$te->parse($html);

# собираем ключи строк таблицы
my %found;
foreach my $ts ($te->tables) {
    foreach my $row ($ts->rows) {
        my @cells = @$row;
        next unless defined $cells[0];
        my $k = $cells[0];
        $k =~ s/\x{a0}//g;
        $k =~ s/^\s+|\s+$//g;
        $found{$k} = 1 if exists $names{$k};
    }
}

my @sensors;
for my $k (sort keys %names) {
    next unless $found{$k};
    push @sensors, {
        '{#TEMPKEY}'  => $names{$k}[0],
        '{#TEMPNAME}' => $names{$k}[1],
    };
}

print to_json({ data => \@sensors }, { utf8 => 1, canonical => 1 })."\n";

sub get_projector_content {
    my ($hostip, $login, $password, $path) = @_;
    my $ua_digest = LWP::UserAgent->new(keep_alive => 1, timeout => 10);
    $ua_digest->credentials("$hostip:80", 'WEB Zone', $login => $password);
    my $r = $ua_digest->get("http://$hostip$path");
    return $r->decoded_content if $r->is_success;

    my $pass_part = $password ? ":$password" : '';
    my $ua = LWP::UserAgent->new(timeout => 10);
    my $r2 = $ua->get("http://$login$pass_part\@$hostip$path");
    if ($r2->is_success) {
        my $content = $r2->decoded_content;
        return $content if $content !~ /Access Error|does not exist/i;
    }
    return undef;
}
