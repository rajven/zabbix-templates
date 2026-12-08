#!/usr/bin/perl
use strict;
use warnings;
use LWP::UserAgent;
use HTTP::Request::Common;
use HTML::TableExtract;
use Encode;
use JSON;

my $TIMEOUT = 10;
$SIG{ALRM} = sub { print '{"status": 1}'."\n"; exit 0; };
alarm($TIMEOUT);

my $hostip   = $ARGV[0] || exit 1;
my $login    = $ARGV[1] // 'admin';
my $password = $ARGV[2] // '';

my $url      = '/cgi-bin/projector_status.cgi?lang=e';
my $self_url = '/cgi-bin/selfcheck.cgi';

my %data;
my $status_code = 0;  # 0 - ошибок нет, данные получены

my $html = get_projector_content($hostip, $login, $password, $url);
if (!$html) {
    print '{"status": 1}'."\n";
    exit 0;
}

my $te = HTML::TableExtract->new();
$te->parse($html);

my $status = {};
foreach my $ts ($te->tables) {
    foreach my $row ($ts->rows) {
        my @cells = @$row;
        my $key;
        for my $i (0 .. $#cells) {
            next unless defined $cells[$i];
            if ($i == 0) {
                $key = $cells[$i];
                $key =~ s/\x{a0}//g if defined $key;
                $key =~ s/^\s+|\s+$//g if defined $key;
                next;
            }
            next unless $key;
            my $val = $cells[$i];
            next unless defined $val;
            $val =~ s/\x{a0}/ /g;          # неразрывный пробел -> обычный
            $val =~ s/^\s+|\s+$//g;
            $val = encode('utf8', $val);
            $status->{$key} //= '';
            $status->{$key} .= ',' . $val if $val ne '';
        }
        if ($key && defined $status->{$key}) {
            $status->{$key} =~ s/^,//;
            $status->{$key} =~ s/,,/,/g;
            $status->{$key} =~ s/,$//;
        }
    }
}

# ===== базовые поля =====
$data{type}  = $status->{'PROJECTOR TYPE'}  // '';
$data{sn}    = $status->{'SERIAL NUMBER'}   // '';
$data{mode}  = $status->{'OPERATING MODE'}  // '';

# POWER: нормализуем пробелы, берём первое слово как статус питания
if (defined $status->{'POWER'}) {
    my $p = $status->{'POWER'};
    $p =~ s/\xa0/ /g;
    $p =~ s/\s+/ /g;
    $p =~ s/^\s+|\s+$//g;
    $data{power} = $p;
    my ($first) = split /\s+/, $p;
    $data{power_state} = defined $first ? $first : '';
} else {
    $data{power} = '';
    $data{power_state} = '';
}

# LIGHT OUTPUT: строка как есть + извлекаем число
$data{light} = $status->{'LIGHT OUTPUT'} // '';
my $light_num;
if ($data{light} =~ /([\d.]+)\s*%/) {
    $light_num = $1;
} elsif ($data{light} =~ /^([\d.]+)$/) {
    $light_num = $1;
}
$data{light_value} = defined $light_num ? $light_num : '0';

# AC VOLTAGE
if (defined $status->{'AC VOLTAGE'}) {
    my $ac = $status->{'AC VOLTAGE'};
    $ac =~ s/\s*V\s*//i;
    $ac =~ s/\s+//g;
    $data{ac} = $ac;
}

# ===== температуры =====
my @temp_keys = (
    'INTAKE AIR TEMPERATURE',
    'INPUT AIR TEMPERATURE',
    'OPTICS MODULE TEMPERATURE',
    'EXHAUST AIR TEMPERATURE',
    'AROUND LAMP TEMPERATURE',
);
my %short = (
    'INTAKE AIR TEMPERATURE'     => 'INTAKE',
    'INPUT AIR TEMPERATURE'      => 'INPUT',
    'OPTICS MODULE TEMPERATURE'  => 'OPTICS',
    'EXHAUST AIR TEMPERATURE'    => 'EXHAUST',
    'AROUND LAMP TEMPERATURE'    => 'AROUND',
);
my %temps;
for my $k (@temp_keys) {
    next unless defined $status->{$k};
    my ($c) = split /\//, $status->{$k};
    $c =~ s/^\s+|\s+$//g if defined $c;
    $c =~ s/°C//g        if defined $c;
    $temps{$short{$k}} = $c + 0 if defined $c && $c ne '' && $c =~ /^-?[\d.]+$/;
}
$data{temperatures} = \%temps;

# ===== self-test =====
$data{self_test} = $status->{'SELF TEST'} // 'No data';

if ($data{self_test} !~ /No errors/i) {
    my $err_html = get_projector_content($hostip, $login, $password, $self_url);
    my @errors;
    if ($err_html) {
        my $ete = HTML::TableExtract->new();
        $ete->parse($err_html);
        foreach my $ts ($ete->tables) {
            foreach my $row ($ts->rows) {
                my @cells = map {
                    defined $_ ? do {
                        my $s = encode('utf8', $_);
                        $s =~ s/\xa0/ /g;
                        $s =~ s/^\s+|\s+$//g;
                        $s =~ s/\s+/ /g;
                        $s;
                    } : ''
                } @$row;
                my $line = join(', ', grep { $_ ne '' } @cells);
                next unless $line;
                next if $line =~ /\[\s*OK\s*\]/i;
                push @errors, $line;
            }
        }
    }
    $data{self_test} = \@errors;
    $status_code = 2;  # ошибка self test
}

# Добавляем поле статуса
$data{status} = $status_code;

print to_json(\%data, { utf8 => 1, canonical => 1 })."\n";

# ===== аутентификация =====
sub get_projector_content {
    my ($hostip, $login, $password, $path) = @_;

    # 1. Digest auth (приоритет, иначе проектор может банить IP)
    my $ua_digest = LWP::UserAgent->new(keep_alive => 1, timeout => 10);
    $ua_digest->credentials("$hostip:80", 'WEB Zone', $login => $password);
    my $r = $ua_digest->get("http://$hostip$path");
    return $r->decoded_content if $r->is_success;

    # 2. Basic auth
    my $pass_part = $password ? ":$password" : '';
    my $ua = LWP::UserAgent->new(timeout => 10);
    my $r2 = $ua->get("http://$login$pass_part\@$hostip$path");
    if ($r2->is_success) {
        my $content = $r2->decoded_content;
        return $content if $content !~ /Access Error|does not exist/i;
    }
    return undef;
}
