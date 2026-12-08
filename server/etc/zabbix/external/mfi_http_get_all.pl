#!/usr/bin/perl
use strict;
use warnings;
use HTTP::Request::Common;
use HTTP::Cookies;
use LWP::UserAgent;
use JSON;

my $TIMEOUT = 30;
$SIG{ALRM} = sub { print '{}'; exit 0; };
alarm($TIMEOUT);

my $ip       = $ARGV[0] || exit 1;
my $login    = $ARGV[1] || 'admin';
my $password = $ARGV[2] || 'password';

my $base_url = "http://$ip";
my %values;

eval {
    my $cookie_jar = HTTP::Cookies->new();
    my $ua = LWP::UserAgent->new;
    $ua->cookie_jar($cookie_jar);
    $ua->timeout(20);

    # один логин
    my $req = POST "$base_url/login.cgi",
        Content_Type => 'form-data',
        Content => [
            uri      => '/sensors/',
            username => $login,
            password => $password,
            Submit   => 'Login',
        ];
    $ua->request($req);

    # собираем analog по сенсорам 1..4
    for my $idx (1..4) {
        my $r = $ua->request(GET "$base_url/sensors/$idx");
        next unless $r->is_success;
        my $data = eval { JSON::decode_json($r->content) };
        next unless $data;
        next unless $data->{status} && $data->{status} =~ /success/i;
        next unless $data->{sensors} && @{$data->{sensors}};
        my $analog = $data->{sensors}[0]->{analog};
        next unless defined $analog;
        $values{$idx} = $analog + 0;
    }
};

print JSON::to_json(\%values, { utf8 => 1, canonical => 1 });
