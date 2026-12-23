#!/usr/bin/perl

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib", "$FindBin::Bin/../lib",
  "$FindBin::RealBin/lib", "$FindBin::RealBin/../lib";
use POE;
use POE::Component::IRC;
use POE::Component::IRC::State;
use POE::Component::IRC::Plugin::NickServID;
use POE::Component::IRC::Plugin::Connector;
use YAML qw/LoadFile DumpFile/;
use Data::Dumper;
use Billygoat::Rules qw(
  RE CHANNEL ACTION TIMEOUT MESSAGE COMPILED CHANCE RANGE CONTINUE
  normalize_action parse_add_args format_rule ban_mask
  build_channel_regexes prepare_config_for_save
);
$Data::Dumper::Indent = 1;

use constant {
    ECHO_PUPPETTING => 0,
    SPAM_TOLERANCE  => 5,
};

$|++;

### Configuration & IRC setup
my $configfile = shift;
if ( !defined $configfile || !length $configfile ) {
    my %seen;
    my @candidates = grep { !$seen{$_}++ } (
        "$FindBin::Bin/../etc/billygoat.yml",
        "$FindBin::RealBin/../etc/billygoat.yml",
        "$FindBin::Bin/billygoat.yml",
        "$FindBin::RealBin/billygoat.yml",
        "/etc/billygoat/billygoat.yml",
        "/etc/billygoat.yml",
    );
    ($configfile) = grep { -f $_ } @candidates;
    die "No config file found (searched: @candidates); pass a path as an argument\n"
      unless defined $configfile;
}
my $config     = LoadFile($configfile);

sub DEBUG {
    return $config->{debug} ? 1 : 0;
}

my $channel =
  DEBUG()
  ? ( $config->{debug_channel} || "#debugchan" )
  : ( $config->{control_channel} || "#billygoat" );
my $nick =
  DEBUG()
  ? ( $config->{debug_nick} || "debuggoat" )
  : ( $config->{nick} || "Billygoat" );
my $pass  = defined $config->{password} ? $config->{password} : "";
my ($irc) = POE::Component::IRC::State->spawn();
my %topics     = ( lc $channel => 1 );
my %stopword;
my $last_timer;
my $last_timer_chl;
my $last_expire;
my %kicks;
my %spam_counter;
my %mode_set;
my @banlist;

# set up defaults
$config->{kick_msg} ||= "kicked";
$config->{action} = normalize_action( $config->{action} || "knockout" );
$config->{channels} ||= "*";
foreach my $rule ( @{ $config->{re_list} || [] } ) {
    $rule->[ACTION] = normalize_action( $rule->[ACTION] )
      if defined $rule->[ACTION];
}

calculate_re();

if ( length $pass ) {
    $irc->plugin_add( 'NickServID',
        POE::Component::IRC::Plugin::NickServID->new( Password => $pass ) );
}

POE::Session->create(
    inline_states => {
        _start          => \&irc_start,
        irc_001         => \&irc_on_connect,
        irc_public      => \&irc_on_public,
        irc_ctcp_action => \&irc_on_public,
        irc_msg         => \&irc_on_msg,
        irc_notice      => \&irc_on_notice,
        irc_topic       => \&irc_on_topic,
        irc_332         => \&irc_on_jointopic,
        irc_331         => \&irc_on_jointopic,
        irc_367         => \&irc_on_banlist,
        irc_chan_mode    => \&irc_on_chanmode,
        irc_kick         => \&irc_on_kick,
        irc_join         => \&irc_on_join,
        irc_nick         => \&irc_on_nick,
        irc_disconnected => \&irc_on_disconnect,

        # irc_352         => \&event_dump, # who replies
        _default => sub {
            return unless DEBUG();
            return if $_[ARG0] eq 'irc_ping';
            event_dump(@_);
            0;
        },
    },
);

POE::Kernel->run;

sub Log {
    print scalar localtime, " - @_\n";
}

sub event_dump {
    print "event: $_[ARG0]... ";
    foreach ( ARG1, ARG2, ARG3 ) {
        if ( ref $_[$_] eq 'ARRAY' ) {
            print "[@{$_[$_]}] ";
        } elsif ( ref $_[$_] ) {
            print "(", ref $_[$_], ") ";
        } elsif ( defined $_[$_] ) {
            print "$_[$_] ";
        } else {
            print ". ";
        }
    }
    print "\n";
}

sub irc_start {
    $irc->yield( register => 'all' );
    $_[HEAP]->{connector} = POE::Component::IRC::Plugin::Connector->new();
    $irc->plugin_add( Connector => $_[HEAP]->{connector} );

    $irc->yield(
        connect => {
            Nick      => $nick,
            Username  => $config->{username} || $nick,
            Ircname   => $config->{irc_name} || "Billygoat",
            Server    => $config->{server} || "irc.foonetic.net",
            Port      => $config->{port} || 6667,
            Password  => $config->{server_pass} || "",
            UseSSL    => $config->{ssl} || 0,
            useipv6   => $config->{ipv6} || 0,
            LocalAddr => $config->{local_address},
        }
    );
}

sub irc_on_banlist {
    my ( $chan, $ban, $who, $when ) = split ' ', $_[ARG1];
    push @banlist, { chan => $chan, ban => $ban, who => $who, when => $when };
}

sub irc_on_chanmode {
    my ($who) = split /!/, $_[ARG0];
    my ( $chan, $mode, $mask ) = @_[ ARG1, ARG2, ARG3 ];
    if ( $mode eq '+b' and defined $mask ) {
        push @banlist,
          { chan => $chan, ban => $mask, who => $who, when => time };
    } elsif ( $mode eq '-b' and defined $mask ) {
        @banlist =
          grep { !( lc $_->{chan} eq lc $chan and $_->{ban} eq $mask ) }
          @banlist;
    }
}

sub irc_on_join {
    my ( $who, $mask ) = split /!/, $_[ARG0];
    my $chl  = $_[ARG1];
    my $lchl = lc $chl;
    my $lwho = lc $who;

    if ( $kicks{$lchl}{$lwho} and time - $kicks{$lchl}{$lwho} <= 1 ) {
        ban( $chl, "*!$mask", 60 );
        kick( $chl, $who,
            "Turn off your autojoin. Or type more slowly.  *mutter*" );
        $irc->yield( privmsg => $channel =>
              "$who autojoined $chl after being kicked.  Undoing." );
    }

    delete $kicks{$lchl}{$lwho};
}

sub irc_on_nick {
    my ($who) = split /!/, $_[ARG0];
    my $newnick = $_[ARG1];

    if ( lc $who eq lc $nick ) {
        Log "Nick changed from $nick to $newnick";
        $nick = $newnick;
    }
}

sub irc_on_disconnect {
    Log("Disconnected...");
    $irc->call( unregister => 'all' );
    exit;
}

sub irc_on_kick {
    my ($kicker) = split /!/, $_[ARG0];
    my $chl      = $_[ARG1];
    my $kickee   = $_[ARG2];
    my $desc     = $_[ARG3];

    Log "$kicker kicked $kickee from $chl";

    # clean up the records of anything older than one second
    foreach my $c ( keys %kicks ) {
        foreach my $n ( keys %{ $kicks{$c} } ) {
            delete $kicks{$c}{$n} if $kicks{$c}{$n} < time - 1;
        }
    }

    $kicks{ lc $chl }{ lc $kickee } = time;
}

sub irc_on_jointopic {
    my ( $chl, $topic ) = @{ $_[ARG2] }[ 0, 1 ];
    $topic =~ s/ ARRAY\(0x\w+\)$//;

    Log "Topic in /$chl/: '$topic'";
    $topics{ lc $chl } = $topic;
}

sub irc_on_topic {
    my ( $who, $chl, $topic ) = ( $_[ARG0], $_[ARG1], $_[ARG2] );
    $who =~ s/!.*//;
    my $lchl = lc $chl;

    Log "$who set topic in $chl: $topic";
    unless ( defined $topics{$lchl} ) {
        $topics{$lchl} = $topic;
        return;
    }

    Log "$who changed the topic in $chl:";
    Log "  Old topic: $topics{$lchl}";
    Log "  New topic: $topic";

    my $is_op =
         $irc->is_channel_operator( $channel, $who )
      || $irc->is_channel_owner( $channel, $who )
      || $irc->is_channel_admin( $channel, $who )
      || $irc->is_channel_operator( $chl, $who )
      || $irc->is_channel_owner( $chl, $who )
      || $irc->is_channel_admin( $chl, $who );

    if (
            lc $who ne lc $nick
        and not $is_op
        and $topics{$lchl} =~ /\|/
        and ( length $topic < 0.5 * length $topics{$lchl}
            or $topic !~ /\|.*\|/ )
      )
    {
        my $info = $irc->nick_info($who);
        Log "$who changed the topic in $chl badly.  Undoing.";
        $irc->yield( privmsg => $channel =>
              "$who changed the topic in $chl badly.  Undoing." );

        if ( ref $info eq 'HASH' and defined $info->{Userhost} ) {
            ban( $chl, "*!$info->{Userhost}", 300 );
        }
        kick( $chl, $who, "Leave the topic alone.  *mutter*" );
        $irc->yield( mode => $chl, "+t" );
        $irc->delay( [ mode => $chl, "-t" ], 300 );

        Log "Restoring topic to $topics{$lchl}";
        $irc->yield( topic => $chl => $topics{$lchl} );
        return;
    }

    $topics{$lchl} = $topic;
}

sub irc_on_notice {
    my ($who) = split /!/, $_[ARG0];
    my $msg = $_[ARG2];

    Log("Notice from $who: $msg");

    my $ns_nick = $config->{nickserv_nick} || 'NickServ';
    my $ns_re   = $config->{nickserv_msg}
      ? $config->{nickserv_msg}
      : qr/now identified for|Password accepted|(?:isn't|is not a) registered|You are now identified/;

    if ( lc $who eq lc $ns_nick and $msg =~ $ns_re ) {
        my $umode = defined $config->{user_mode} ? $config->{user_mode} : "+B";
        $irc->yield( mode => $nick => $umode ) if length $umode;
        unless ( $config->{hide_hostmask} ) {
            $irc->yield( mode => $nick => "-x" );
        }
        $irc->yield( join => $channel );
        unless ( DEBUG() ) {
            Log("Autojoining channels");
            foreach ( keys %{ $config->{autojoin} || {} } ) {
                $irc->yield( join => $_ );
                Log("... $_");
            }
        }
    }
}

sub echo {
    my ( $who, $chl, $msg ) = @_;

    if ( lc $chl ne lc $channel ) {
        $irc->yield( privmsg => $channel => "(PM $who:) $msg" );
    }
    $irc->yield( privmsg => $chl => $msg );

}

sub irc_on_msg {
    my ($who) = split /!/, $_[ARG0];
    my $chl = $_[ARG1];
    $chl = $chl->[0];
    my $msg = $_[ARG2];

    Log("private: $who ($chl): $msg") if $config->{log_pm};
    if (   $irc->is_channel_operator( $channel, $who )
        or $irc->is_channel_owner( $channel, $who )
        or $irc->is_channel_admin( $channel, $who ) )
    {    # only ops can give actual commands
        if ( substr( $chl, 0, 1 ) eq '#' ) {
            return unless $msg =~ s/^\s*\Q$nick\E[:,]\s*//i;
        } else {
            $chl = $who;
        }
        my ( $cmd, $arg ) = split ' ', $msg, 2;
        return unless defined $cmd;
        $arg = '' unless defined $arg;

        if ( $cmd eq 'add' ) {

            # parse the options
            my %args = parse_add_args($arg);
            $args{channel} ||= $config->{channels};
            $args{action}  ||= $config->{action};
            $args{timeout} ||= 0;
            $args{message} ||= $config->{kick_msg};
            $args{chance}  ||= 100;
            $arg = defined $args{re} ? $args{re} : '';

            # try to compile the remainder as a RE
            $arg =~ s/^\s+|\s+$//g;
            unless ( length $arg ) {
                $irc->yield( privmsg => $chl => "Missing regular expression!" );
                return;
            }
            eval { qr/$arg/i };
            if ($@) {
                $irc->yield( privmsg => $chl => "Failed to compile: $@" );
            } else {

                # RE, chls, action, timeout, message, compiled, chance, range, continue
                push @{ $config->{re_list} },
                  [
                    $arg,
                    $args{channel},
                    $args{action},
                    $args{timeout},
                    $args{message},
                    undef,
                    $args{chance},
                    $args{range},
                    $args{continue},
                  ];
                calculate_re();
                save();
                echo( $who, $chl, "Added '$arg'" );
            }
        } elsif ( $cmd eq 'edit' ) {

            # get the rule number
            my $number;
            if ( defined $arg and $arg =~ s/^(\d+)\s+// and $1 >= 1 ) {
                $number = $1 - 1;
            } else {
                $irc->yield( privmsg => $chl => "Invalid rule number!" );
                return;
            }

            # parse the rest of the options
            my %args = parse_add_args($arg);
            if ( defined $args{re} ) {
                $args{re} =~ s/^\s+|\s+$//g;
                if ( length $args{re} ) {
                    eval { qr/$args{re}/i };
                    if ($@) {
                        $irc->yield(
                            privmsg => $chl => "Failed to compile: $@" );
                        return;
                    }
                }
            }

            if (    $config->{re_list}
                and $number < @{ $config->{re_list} }
                and $config->{re_list}[$number] )
            {
                $config->{re_list}[$number][CHANNEL] = $args{channel}
                  if ( exists $args{channel} );
                $config->{re_list}[$number][ACTION] = $args{action}
                  if ( exists $args{action} );
                $config->{re_list}[$number][TIMEOUT] = $args{timeout}
                  if ( exists $args{timeout} );
                $config->{re_list}[$number][MESSAGE] = $args{message}
                  if ( exists $args{message} );
                $config->{re_list}[$number][CHANCE] = $args{chance}
                  if ( exists $args{chance} );
                $config->{re_list}[$number][RANGE] = $args{range}
                  if ( exists $args{range} );
                $config->{re_list}[$number][CONTINUE] = $args{continue}
                  if ( exists $args{continue} );
                $config->{re_list}[$number][RE] = $args{re}
                  if ( defined $args{re} and length $args{re} );
                $irc->yield( privmsg => $chl =>
                      format_rule( $number + 1, $config->{re_list}[$number] )
                );
                calculate_re();
                save();
            } else {
                $irc->yield( privmsg => $chl => "No such rule!" );
            }
        } elsif ( $cmd eq 'delete' ) {
            my $rules = $config->{re_list} || [];
            if (    defined $arg
                and $arg =~ /^\d+$/
                and $arg >= 1
                and $arg <= @$rules )
            {
                my $line = splice( @$rules, $arg - 1, 1 );
                calculate_re();
                save();
                echo( $who, $chl, "Removed line #$arg: $line->[RE]" );
            } else {
                my $shown = defined $arg ? $arg : '';
                $irc->yield( privmsg => $chl => "Invalid line number $shown" );
            }
        } elsif ( $cmd eq 'list' ) {
            my $rules = $config->{re_list} || [];
            unless (@$rules) {
                $irc->yield( privmsg => $chl => "List is empty." );
                return;
            }

            if ( defined $arg and $arg =~ /^\d+$/ ) {
                if ( $arg >= 1 and $arg <= @$rules ) {
                    $irc->yield( privmsg => $chl =>
                          format_rule( $arg, $rules->[ $arg - 1 ] ) );
                } else {
                    $irc->yield(
                        privmsg => $chl => "Invalid rule number $arg" );
                }
            } elsif ( defined $arg and $arg =~ /^(\d+)-(\d+)$/ ) {
                my ( $start, $end ) = ( $1, $2 );
                $start = 1      if $start < 1;
                $end   = @$rules if $end > @$rules;
                if ( $start > $end ) {
                    $irc->yield(
                        privmsg => $chl => "Invalid rule range $arg" );
                    return;
                }
                foreach my $idx ( $start .. $end ) {
                    $irc->yield( privmsg => $chl =>
                          format_rule( $idx, $rules->[ $idx - 1 ] ) );
                }
            } elsif ( defined $arg and $arg =~ /\S/ ) {
                eval { qr/$arg/i };
                if ($@) {
                    $irc->yield( privmsg => $chl => "Invalid RE /$arg/: $@" );
                    return;
                }

                my $num = 0;
                foreach my $rule (@$rules) {
                    $num++;
                    next
                      unless ( defined $rule->[RE] and $rule->[RE] =~ /$arg/i )
                      or ( defined $rule->[MESSAGE]
                          and $rule->[MESSAGE] =~ /$arg/i );
                    $irc->yield(
                        privmsg => $chl => format_rule( $num, $rule ) );
                }
            } else {
                $irc->yield(
                    privmsg => $chl => "Not listing the entire list." );
            }
        } elsif ( $cmd eq 'nostar' ) {
            unless ( $arg =~ /^#?[-\w]+$/ ) {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
                return;
            }
            $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
            $config->{nostar}{ lc $arg } = 1;
            save();
            echo( $who, $chl, "$arg will not activate '*' rules" );
        } elsif ( $cmd eq 'star' ) {
            unless ( $arg =~ /^#?[-\w]+$/ ) {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
                return;
            }
            $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
            delete $config->{nostar}{$arg};
            delete $config->{nostar}{ lc $arg };
            save();
            echo( $who, $chl, "$arg will activate '*' rules" );
        } elsif ( $cmd eq 'ignore' ) {
            if ( $arg =~ /^[A-Za-z_\-\[\]\\^{}|`][A-Za-z0-9_\-\[\]\\^{}|`]*$/ )
            {
                $config->{ignore}{ lc $arg } = 1;
                save();
                echo( $who, $chl, "Ignoring $arg" );
            } else {
                $irc->yield( privmsg => $chl => "Invalid nick '$arg'" );
            }
        } elsif ( $cmd eq 'unignore' ) {
            if ( $arg =~ /^[A-Za-z_\-\[\]\\^{}|`][A-Za-z0-9_\-\[\]\\^{}|`]*$/ )
            {
                delete $config->{ignore}{ lc $arg };
                save();
                echo( $who, $chl, "Not ignoring $arg" );
            } else {
                $irc->yield( privmsg => $chl => "Invalid nick '$arg'" );
            }
        } elsif ( $cmd eq 'part' ) {
            if ( $arg =~ /^#?[-\w]+$/ ) {
                $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
                $irc->yield( part => $arg );
                echo( $who, $chl, "Leaving $arg" );
                delete $topics{ lc $arg };
            } else {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
            }
        } elsif ( $cmd eq 'join' ) {
            if ( $arg =~ /^#?[-\w]+$/ ) {
                $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
                $irc->yield( join => $arg );
                echo( $who, $chl, "Joining $arg" );
                $topics{ lc $arg } = undef;
            } else {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
            }
        } elsif ( $cmd eq 'autojoin' ) {
            if ( $arg =~ /^#?[-\w]+$/ ) {
                $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
                $config->{autojoin}{$arg} = 1;
                save();
                echo( $who, $chl, "$arg added to autojoin" );
            } else {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
            }
        } elsif ( $cmd eq 'unautojoin' ) {
            if ( $arg =~ /^#?[-\w]+$/ ) {
                $arg = "#$arg" unless substr( $arg, 0, 1 ) eq '#';
                delete $config->{autojoin}{$arg};
                save();
                echo( $who, $chl, "$arg removed from autojoin" );
            } else {
                $irc->yield( privmsg => $chl => "Invalid channel name '$arg'" );
            }
        } elsif ( $cmd eq 'nick' ) {
            unless ( $arg =~ /\S/ ) {
                $irc->yield( privmsg => $chl => "Invalid nick '$arg'" );
                return;
            }
            $irc->yield( nick => $arg );
            echo( $who, $chl, "nicking to $arg" );
        } elsif ( $cmd eq 'restart' ) {
            echo( $who, $chl, "restarting" );
            $irc->yield( quit => "Restarting" );
        } elsif ( $cmd eq 'banlist' ) {
            if ( $arg =~ /\S/ ) {
                my $found = 0;
                foreach my $ban (@banlist) {
                    foreach ( values %$ban ) {
                        if ( index( $_, $arg ) >= 0 ) {
                            if ( $found++ < 20 ) {
                                $irc->yield(
                                    privmsg => $chl => format_ban($ban) );
                            }
                            last;
                        }
                    }
                }
                if ( $found == 0 ) {
                    $irc->yield(
                        privmsg => $chl => "None of the bans matched." );
                } elsif ( $found >= 20 ) {
                    $irc->yield( privmsg => $chl =>
                          "... $found found, stopped after 20" );
                }
            } else {
                $irc->yield(
                    privmsg => $chl => scalar(@banlist) . " bans known" );
            }
        } elsif ( $cmd eq 'dump' ) {
            print Dumper $config;
        } elsif ( $cmd eq 'help' ) {
            my %help = (
                add => [ "add <args>", "" ],
                'delete' =>
                  [ "delete <line #>", "Remove a line from the rules" ],
                edit => [
                    "edit <line #> <args>",
                    "Edit a given rule, accept the same arguments as add"
                ],
                list => [
                    "list [filter|number|range]",
                    "Show all the rules that match <filter>"
                ],
                banlist => [ "banlist [filter]", "search the ban list" ],
                part =>
                  [ "part #channel", "Leave #channel (for this session)" ],
                'join' =>
                  [ "join #channel", "Join #channel (for this session)" ],
                autojoin => [
                    "autojoin #channel",
                    "Add #channel to the list of always joined channels"
                ],
                unautojoin => [
                    "unautojoin #channel",
                    "Remove #channel from autojoin list"
                ],
                ignore => [ "ignore <nick>", "ignore all lines from nick" ],
                unignore =>
                  [ "unignore <nick>", "remove nick from ignore list" ],
                star => [ "star <chl>", "undo 'nostar' on this channel" ],
                nostar =>
                  [ "nostar <chl>", "ignore '*' rules for this channel" ],
                nick => [
                    "nick <nick>",
                    "renick to nick. "
                      . "note, this does not affect any hardcoded names in rules"
                ],
                restart  => [ "restart", "quit and (hopefully), restart" ],
                stopword => [
                    "stopword <string>",
                    "kickban the next person to mention"
                      . " the string in this channel"
                ],
                extend => [
                    "extend that by <time>",
                    "extends the last ban by the specified time.  "
                      . "Accepts 3m, 2h, etc."
                ],
                help => [ "help <cmd>", "show more detailed help on cmd" ],
            );
            if ($arg) {
                if ( $arg eq 'add' ) {
                    $irc->yield( privmsg => $chl => $_ ) foreach (
                        "Add a new action line: add [options] <regular expression>",
                        "optional flags:",
                        "-channels \"#chan1 #chan2\" | -channel #chan1",
                        "-action (kb|ko|kn|shutup|kick|say|do|spam)",
                        "-timeout nnn[smhd]-nnn[smhd] "
                        . "(for ko, kick, say and do, range optional)",
                        "-message \"something to say\" (kick message)",
                        "-prob nn% (defaults to 100%)",
                        "-continue (examine rules after this match)",
                    );
                } elsif ( exists $help{$arg} ) {
                    $irc->yield(
                        privmsg => $chl => join " - ",
                        @{ $help{$arg} }
                    );
                } else {
                    $irc->yield(
                        privmsg => $chl => "No detailed help for $arg" );
                }
            } else {
                $irc->yield(
                    privmsg => $chl => "Commands: " . join " | ",
                    sort keys %help
                );
            }
        }
    } else {
        Log("not talking to $who");
    }

    return;
}

sub irc_on_connect {
    Log("Connected...");
    my $ident =
      exists $config->{identify_before_autojoin}
      ? $config->{identify_before_autojoin}
      : ( length $pass ? 1 : 0 );
    if ( $ident and length $pass ) {
        Log("Identifying...");
        my $ns_nick = $config->{nickserv_nick} || 'NickServ';
        $irc->yield( privmsg => $ns_nick => "identify $pass" );
    } else {
        Log("Skipping identify...");
        my $umode = defined $config->{user_mode} ? $config->{user_mode} : "+B";
        $irc->yield( mode => $nick => $umode ) if length $umode;
        $irc->yield( join => $channel );
        unless ( DEBUG() ) {
            foreach ( keys %{ $config->{autojoin} || {} } ) {
                $irc->yield( join => $_ );
            }
        }
    }
    Log("Done.");
}

sub irc_on_public {
    my ($who) = split /!/, $_[ARG0];
    my $chl = $_[ARG1];
    $chl = $chl->[0];
    my $msg = $_[ARG2];

    if ( lc $chl eq lc $channel ) {
        irc_on_msg(@_);
        return;
    }

    if ( exists $config->{ignore}{ lc $who } ) {
        # Log("ignoring $who");
        return;
    }

    my $matched = act( $chl, $chl, $who, $_[ARG0], $msg );
    if (    not $matched
        and not exists $config->{nostar}{$chl}
        and not exists $config->{nostar}{ lc $chl } )
    {
        act( $chl, "*", $who, $_[ARG0], $msg );
    }
    _check_stopwords( $chl, $who, $_[ARG0], $msg );

    if (   $irc->is_channel_operator( $channel, $who )
        or $irc->is_channel_owner( $channel, $who )
        or $irc->is_channel_admin( $channel, $who ) )
    {
        if ( $msg =~ /^\Q$nick\E[:,]\s*stopword (.*)/i ) {
            my $arg = $1;
            $arg =~ s/^\s+|\s+$//g;
            return unless length $arg;
            $stopword{$arg} = [ $chl, time ];
            $irc->yield( privmsg => $chl =>
                  "Okay, next person to say '$arg' gets kickbanned." );
            $irc->yield( privmsg => $channel => "$who set stopword '$arg'" );
            Log "$who set stopword $arg in $chl";
            return;
        }

        if (
            $msg =~
            /^\Q$nick\E[:,]\s*extend (?:that )?(?:by )?(\d+)\s*([smhd])/i )
        {
            my ( $amount, $unit ) = ( $1, lc $2 );
            my %mult = ( s => 1, m => 60, h => 3600, d => 86400 );
            if (    $last_timer
                and defined $last_timer_chl
                and $last_timer_chl eq lc $chl )
            {
                my $flags = $irc->delay_remove($last_timer);
                $last_expire += $amount * $mult{$unit};
                if ( ref $flags and $last_expire > time ) {
                    my $mask = $flags->[3];
                    $last_timer = $irc->delay( $flags, $last_expire - time );
                    $irc->yield(
                        privmsg => $chl => "Okay, extending $mask ban." );
                    $irc->yield( privmsg => $channel =>
                            "$who set extended ban by $amount$unit, now expiring in "
                          . ( $last_expire - time )
                          . " seconds." );
                    Log "$who extended ban in $chl by $amount$unit";
                    return;
                }
            }

            $irc->yield( privmsg => $chl => "Sorry, you're too late." );
            return;
        }
    }
}

sub act {
    my ( $chl, $chanmask, $who, $userhost, $msg ) = @_;
    my $matched = 0;
    my $lchan   = lc $chanmask;

    if ( defined $config->{re}{$lchan} and $msg =~ $config->{re}{$lchan} )
    {
        my $c = 0;
        foreach my $re ( @{ $config->{re_list} } ) {
            $c++;
            next
              unless grep { lc $_ eq $lchan }
              split ' ', ( $re->[CHANNEL] || '' );
            next unless $re->[COMPILED];
            next unless $msg =~ $re->[COMPILED];

            my $banmask = ban_mask($userhost);

            Log( "Matched: ", Dumper $re);

            if ( $re->[CHANCE] and $re->[CHANCE] < 100 ) {
                unless ( rand(100) < $re->[CHANCE] ) {
                    Log("failed to executing ($re->[CHANCE]%)");
                    next;
                }
            }

            my $timeout = $re->[TIMEOUT] || 0;
            if ( $re->[TIMEOUT] and $re->[RANGE] and $re->[RANGE] > $re->[TIMEOUT] ) {
                $timeout += int( rand( $re->[RANGE] - $re->[TIMEOUT] ) );
                $irc->yield( privmsg => $channel =>
                        "$who triggered $re->[ACTION] (rule $c: /$re->[RE]/) "
                      . "for ${timeout}s in $chl" );
            } else {
                $irc->yield( privmsg => $channel =>
                        "$who triggered $re->[ACTION] (rule $c: /$re->[RE]/) "
                      . "in $chl" );
            }

            if ( $re->[ACTION] eq 'kick' ) {
                Log("kicking ($chl: $timeout) $re->[MESSAGE]");
                yield_or_delay(
                    $timeout,
                    kick => $chl,
                    $who, $re->[MESSAGE] || "PUNT"
                );
            } elsif ( $re->[ACTION] eq 'say' ) {
                Log("saying ($chl: $timeout) $re->[MESSAGE]");
                yield_or_delay(
                    $timeout,
                    privmsg => $chl,
                    $re->[MESSAGE] || "Goatgoatgoat"
                );
            } elsif ( $re->[ACTION] eq 'do' ) {
                Log("doing ($chl: $timeout) $re->[MESSAGE]");
                yield_or_delay(
                    $timeout,
                    ctcp => $chl,
                    "ACTION $re->[MESSAGE]"
                );
            } elsif ( $re->[ACTION] eq 'kickban' ) {
                Log("kbing ($chl) $banmask, $re->[MESSAGE]");
                ban( $chl, $banmask );
                kick( $chl, $who, $re->[MESSAGE] );
            } elsif ( $re->[ACTION] eq 'knockout' ) {
                my $ban_time = $timeout || $config->{timeout} || 300;
                Log("koing ($chl) $banmask, $re->[MESSAGE] for $ban_time");
                ban( $chl, $banmask, $ban_time );
                kick( $chl, $who, $re->[MESSAGE] );
            } elsif ( $re->[ACTION] eq 'shutup' ) {
                my $ban_time = $timeout || $config->{timeout} || 300;
                Log( "shutting up ($chl) $banmask, $re->[MESSAGE] for $ban_time"
                );
                ban( $chl, "~q:$banmask", $ban_time );
                if ( $re->[MESSAGE] ) {
                    $irc->yield( privmsg => $chl => $re->[MESSAGE] );
                }
            } elsif ( $re->[ACTION] eq 'spam' ) {
                my $mode = $re->[MESSAGE];
                unless ($mode =~ /^\+[MRNtmiG]+$/) {
                    Log( "Ignoring invalid mode: $re->[MESSAGE]" );
                    next;
                }
                $mode =~ s/\+//;

                if ( exists $spam_counter{$chl}{$mode}
                    and time - $spam_counter{$chl}{$mode}[0] < 10 )
                {
                    $spam_counter{$chl}{$mode}[0] = time;
                    $spam_counter{$chl}{$mode}[1]++;
                } else {
                    $spam_counter{$chl}{$mode} = [ time, 1 ];
                }

                Log( "Triggering '$mode' spam token in $chl. Current" .
                     " count: $spam_counter{$chl}{$mode}[1].");

                if (
                    $spam_counter{$chl}{$mode}[1] > SPAM_TOLERANCE
                    and ( not exists $mode_set{$chl}{$mode}
                        or time - $mode_set{$chl}{$mode} > $timeout )
                  )
                {
                    Log( "Setting mode +$mode on $chl" );
                    $irc->yield( privmsg => $chl =>
                            "Locking down channel. If you can't speak, register your nick. "
                          . "/msg nickserv help register" );
                    mode( $chl, $mode, $timeout );
                }
            }

            if ( not $re->[CONTINUE] ) {
                $matched = 1;
                last;
            }
        }
    }

    return $matched;
}

sub _check_stopwords {
    my ( $chl, $who, $userhost, $msg ) = @_;

    foreach my $stop ( keys %stopword ) {
        next unless lc $chl eq lc $stopword{$stop}[0];
        next unless $msg =~ /\b\Q$stop\E\b/i;

        if ( time - $stopword{$stop}[1] > 600 ) {
            delete $stopword{$stop};
            next;
        }

        my $banmask = ban_mask($userhost);
        $irc->yield( privmsg => $channel => "$who triggered stopword $stop" );
        Log "$who triggered stopword $stop in $chl";
        ban( $chl, $banmask, 300 );
        kick( $chl, $who, "Jackpot!!!" );

        delete $stopword{$stop};
        last;
    }
}

sub yield_or_delay {
    my ( $timeout, @args ) = @_;
    if ($timeout) {
        $irc->delay( [@args], $timeout );
    } else {
        $irc->yield(@args);
    }
}

sub mode {
    my ( $chl, $mode, $timeout ) = @_;
    $irc->yield( mode => $chl, "+$mode" );
    $timeout ||= 300;    # default timeout is 5 minutes if it's not specified
    $irc->delay( [ mode => $chl, "-$mode" ], $timeout );
    $mode_set{$chl}{$mode} = time;
}

sub ban {
    my ( $chl, $mask, $timeout ) = @_;
    $irc->yield( mode => $chl, "+b", $mask );
    if ( defined $timeout and $timeout > 0 ) {
        $last_timer     = $irc->delay( [ mode => $chl, "-b", $mask ], $timeout );
        $last_timer_chl = lc $chl;
        $last_expire    = time + $timeout;
    }
}

sub kick {
    my ( $chl, $nick, $msg ) = @_;
    $irc->yield( kick => $chl, $nick, $msg || "PUNT" );
}

sub save {
    DumpFile( $configfile, prepare_config_for_save($config) );
}

sub calculate_re {
    $config->{re} = build_channel_regexes(
        $config->{re_list},
        sub {
            my ( $pattern, $err ) = @_;
            Log "Failed to compile $pattern: $err";
        }
    );
    print "RE: ", Dumper $config->{re};
}

sub format_ban {
    my $ban = shift;
    return sprintf(
        "%16s %16s %s (%s)",
        @{$ban}{qw/chan who ban/},
        scalar localtime $ban->{when}
    );
}
