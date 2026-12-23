#!/usr/bin/perl
#  Offline mojibake audit, per-row repair, and InnoDB/utf8mb4 migration helper
#  for xkcd-Bucket databases.
#
#  Safe by default: runs read-only unless --apply is explicitly passed.
#  Always test against a backup / staging copy of the database first!

use strict;
use warnings;
use Encode qw/decode encode FB_CROAK LEAVE_SRC/;
use Getopt::Long qw/GetOptions/;
use YAML qw/LoadFile/;

# Exact MySQL latin1 (cp1252 + 5 passthrough holes 0x81,0x8D,0x8F,0x90,0x9D)
my %CP1252_EXTRA = (
    0x20AC => 0x80, 0x201A => 0x82, 0x0192 => 0x83, 0x201E => 0x84,
    0x2026 => 0x85, 0x2020 => 0x86, 0x2021 => 0x87, 0x02C6 => 0x88,
    0x2030 => 0x89, 0x0160 => 0x8A, 0x2039 => 0x8B, 0x0152 => 0x8C,
    0x017D => 0x8E, 0x2018 => 0x91, 0x2019 => 0x92, 0x201C => 0x93,
    0x201D => 0x94, 0x2022 => 0x95, 0x2013 => 0x96, 0x2014 => 0x97,
    0x02DC => 0x98, 0x2122 => 0x99, 0x0161 => 0x9A, 0x203A => 0x9B,
    0x0153 => 0x9C, 0x017E => 0x9E, 0x0178 => 0x9F,
);
my %CP1252_DECODE = reverse %CP1252_EXTRA;

my @TARGETS = (
    { table => 'bucket_facts',  pk => 'id', cols => [qw/fact verb tidbit/] },
    { table => 'bucket_items',  pk => 'id', cols => [qw/channel what user/] },
    { table => 'bucket_values', pk => 'id', cols => [qw/value/] },
    { table => 'bucket_vars',   pk => 'id', cols => [qw/name/] },
    { table => 'genders',       pk => 'id', cols => [qw/nick/] },
);

sub encode_mysql_latin1 {
    my ($str) = @_;
    my $out = '';
    for my $ch ( split //, $str ) {
        my $ord = ord($ch);
        if ( $ord <= 0xFF ) {
            $out .= chr($ord);
        } elsif ( exists $CP1252_EXTRA{$ord} ) {
            $out .= chr( $CP1252_EXTRA{$ord} );
        } else {
            return undef;
        }
    }
    return $out;
}

sub decode_mysql_latin1 {
    my ($bytes) = @_;
    my $out = '';
    for my $b ( unpack 'C*', $bytes ) {
        if ( exists $CP1252_DECODE{$b} ) {
            $out .= chr( $CP1252_DECODE{$b} );
        } else {
            $out .= chr($b);
        }
    }
    return $out;
}

# Attempt one layer of un-mojibake on a decoded Unicode string:
# interpret characters as MySQL latin1 (cp1252) bytes, then decode strictly as UTF-8.
sub try_unmojibake_once {
    my ($str) = @_;
    return undef unless $str =~ /[^\x00-\x7F]/;

    my $bytes = encode_mysql_latin1($str);
    return undef unless defined $bytes;

    my $copy    = $bytes;
    my $decoded = eval { decode( 'UTF-8', $copy, FB_CROAK | LEAVE_SRC ) };
    return undef if $@ or !defined $decoded;

    # Reject if decoding produced no change, replacement chars, or C1 control chars
    return undef if $decoded eq $str;
    return undef if $decoded =~ /[\x{FFFD}\x{0080}-\x{009F}]/;

    # Must actually contain at least one non-ASCII Unicode character (rules out weird ASCII)
    return undef unless $decoded =~ /[^\x00-\x7F]/;

    return $decoded;
}

# Classify raw bytes stored in a MySQL column.
# Returns ($category, $fixed_utf8_bytes_or_undef, $layers)
# Categories:
#   ascii        - pure 7-bit ASCII (no change needed)
#   clean_utf8   - valid single-encoded UTF-8 bytes (no change needed)
#   double_utf8  - double-encoded UTF-8 (layers == 1)
#   multi_utf8   - triple+ encoded UTF-8 (layers >= 2)
#   raw_cp1252   - non-UTF-8 legacy cp1252/latin1 bytes (fixable to UTF-8)
#   mixed_utf8   - valid UTF-8 with both clean and mojibake spans in same string
#   ambiguous    - contains U+FFFD, C1 controls, or undecodable bytes
sub classify_bytes {
    my ($raw) = @_;
    return ( 'ascii', undef, 0 )
      if !defined $raw or $raw !~ /[\x80-\xFF]/;

    my $copy = $raw;
    my $u    = eval { decode( 'UTF-8', $copy, FB_CROAK | LEAVE_SRC ) };

    if ( !$@ and defined $u ) {
        return ( 'ambiguous', undef, 0 ) if $u =~ /\x{FFFD}/;

        # Try peeling whole-string mojibake layers (up to 4)
        my $cur    = $u;
        my $layers = 0;
        while ( $layers < 4 ) {
            my $next = try_unmojibake_once($cur);
            last unless defined $next;
            $cur = $next;
            $layers++;
        }

        if ( $layers == 1 ) {
            return ( 'double_utf8', encode( 'UTF-8', $cur ), 1 );
        } elsif ( $layers >= 2 ) {
            return ( 'multi_utf8', encode( 'UTF-8', $cur ), $layers );
        }

        # Check for mixed row: contains both already-clean Unicode and a
        # mojibake non-ASCII span (e.g., after partial manual editing).
        my $mixed_fixed = $u;
        my $span_fixes  = 0;
        $mixed_fixed =~ s{([^\x00-\x7F]+)}{
            my $span = $1;
            my $un = try_unmojibake_once($span);
            if ( defined $un ) {
                $span_fixes++;
                $un;
            } else {
                $span;
            }
        }ge;
        if ( $span_fixes > 0 ) {
            return ( 'mixed_utf8', encode( 'UTF-8', $mixed_fixed ), $span_fixes );
        }

        return ( 'ambiguous', undef, 0 ) if $u =~ /[\x{0080}-\x{009F}]/;
        return ( 'clean_utf8', undef, 0 );
    }

    # Not valid UTF-8: check if it is clean legacy cp1252/latin1
    my $cp = decode_mysql_latin1($raw);
    if ( $cp =~ /[\x{0080}-\x{009F}]/ ) {
        return ( 'ambiguous', undef, 0 );
    }
    return ( 'raw_cp1252', encode( 'UTF-8', $cp ), 1 );
}

sub emit_migration_sql {
    my ($collation) = @_;
    $collation ||= 'utf8mb4_unicode_ci';
    print <<"SQL";
-- Two-step safe InnoDB + utf8mb4 migration for xkcd-Bucket.
--
-- IMPORTANT:
-- 1. Take a full mysqldump backup BEFORE running any ALTER TABLE.
-- 2. Run `fix_mojibake.pl --inspect` and resolve any reported UNIQUE key
--    collisions under $collation before migrating.
-- 3. If your latin1 columns currently store raw UTF-8 bytes (the standard
--    Bucket configuration), you MUST convert through VARBINARY/BLOB first.
--    Running `CONVERT TO CHARACTER SET utf8mb4` directly would double-encode
--    every clean UTF-8 row!
-- 4. After converting tables, run `fix_mojibake.pl --dry-run` (then `--apply`
--    once reviewed) and enable `mysql_enable_utf8mb4 => 1` in bucket.pl.

-- bucket_facts
ALTER TABLE bucket_facts
  ENGINE=InnoDB,
  MODIFY `fact`   VARBINARY(128) NOT NULL,
  MODIFY `tidbit` BLOB           NOT NULL,
  MODIFY `verb`   VARBINARY(16)  NOT NULL;

ALTER TABLE bucket_facts
  DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
  MODIFY `fact`   VARCHAR(128) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL,
  MODIFY `tidbit` TEXT         CHARACTER SET utf8mb4 COLLATE $collation NOT NULL,
  MODIFY `verb`   VARCHAR(16)  CHARACTER SET utf8mb4 COLLATE $collation NOT NULL DEFAULT 'is';

-- bucket_items
ALTER TABLE bucket_items
  ENGINE=InnoDB,
  MODIFY `channel` VARBINARY(64)  NOT NULL,
  MODIFY `what`    VARBINARY(255) NOT NULL,
  MODIFY `user`    VARBINARY(64)  NOT NULL;

ALTER TABLE bucket_items
  DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
  MODIFY `channel` VARCHAR(64)  CHARACTER SET utf8mb4 COLLATE $collation NOT NULL,
  MODIFY `what`    VARCHAR(255) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL,
  MODIFY `user`    VARCHAR(64)  CHARACTER SET utf8mb4 COLLATE $collation NOT NULL;

-- bucket_values
ALTER TABLE bucket_values
  ENGINE=InnoDB,
  MODIFY `value` VARBINARY(32) NOT NULL;

ALTER TABLE bucket_values
  DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
  MODIFY `value` VARCHAR(32) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL;

-- bucket_vars
ALTER TABLE bucket_vars
  ENGINE=InnoDB,
  MODIFY `name` VARBINARY(16) NOT NULL;

ALTER TABLE bucket_vars
  DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
  MODIFY `name` VARCHAR(16) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL;

-- genders
ALTER TABLE genders
  ENGINE=InnoDB,
  MODIFY `nick` VARBINARY(30) NOT NULL;

ALTER TABLE genders
  DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
  MODIFY `nick` VARCHAR(30) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL;

-- mainlog (if present)
-- ALTER TABLE mainlog ENGINE=InnoDB, MODIFY `msg` VARBINARY(512) NOT NULL;
-- ALTER TABLE mainlog DEFAULT CHARSET=utf8mb4 COLLATE=$collation,
--   MODIFY `msg` VARCHAR(512) CHARACTER SET utf8mb4 COLLATE $collation NOT NULL;
SQL
}

sub main {
    my $config_path = '/home/bucket/etc/bucket.yml';
    my $dsn;
    my $user;
    my $pass;
    my $inspect        = 0;
    my $dry_run        = 1;
    my $apply          = 0;
    my $fix_cp1252     = 0;
    my $fix_mixed      = 0;
    my $emit_sql       = 0;
    my $collation      = 'utf8mb4_unicode_ci';
    my $sample_limit   = 15;
    my $report_path    = '';
    my $ambiguous_path = '';
    my $help           = 0;

    GetOptions(
        'config=s'           => \$config_path,
        'dsn=s'              => \$dsn,
        'user=s'             => \$user,
        'password=s'         => \$pass,
        'inspect'            => \$inspect,
        'dry-run!'           => \$dry_run,
        'apply'              => \$apply,
        'fix-cp1252'         => \$fix_cp1252,
        'fix-mixed'          => \$fix_mixed,
        'emit-migration-sql' => \$emit_sql,
        'collation=s'        => \$collation,
        'samples=i'          => \$sample_limit,
        'report=s'           => \$report_path,
        'ambiguous=s'        => \$ambiguous_path,
        'help|h'             => \$help,
    ) or die "Run with --help for usage.\n";

    if ($help) {
        print <<'USAGE';
Usage: fix_mojibake.pl [options]

  --config=PATH          Bucket YAML config (default: /home/bucket/etc/bucket.yml)
  --dsn=DSN              Override DBI DSN
  --user=USER            Override DB username
  --password=PASS        Override DB password
  --inspect              Show table metadata, encoding breakdown, samples, and
                         utf8mb4 UNIQUE-key collision checks (read-only)
  --dry-run              Audit all rows and write proposed changes (default)
  --apply                Apply unambiguous fixes (double_utf8, multi_utf8) to DB
  --fix-cp1252           Also convert raw_cp1252 rows to UTF-8 when applying
  --fix-mixed            Also repair mixed_utf8 rows per-span when applying
  --report=FILE          Write proposed changes TSV to FILE
  --ambiguous=FILE       Write ambiguous/mixed rows TSV to FILE for manual review
  --samples=N            Number of sample rows to print per category (default: 15)
  --emit-migration-sql   Print safe two-step InnoDB + utf8mb4 ALTER TABLE SQL
  --collation=NAME       Target collation for checks/SQL (default: utf8mb4_unicode_ci)
USAGE
        return 0;
    }

    if ($emit_sql) {
        emit_migration_sql($collation);
        return 0;
    }

    $dry_run = 0 if $apply;

    if ( !$dsn and -f $config_path ) {
        my $cfg = LoadFile($config_path);
        $dsn  ||= $cfg->{db_dsn};
        $user ||= $cfg->{db_username};
        $pass //= $cfg->{db_password};
    }
    die "Missing DB DSN (pass --config or --dsn)\n" unless $dsn;

    require DBI;
    # Use raw connection (no mysql_enable_utf8) so HEX(col) and raw bytes are exact
    my $dbh = DBI->connect(
        $dsn, $user, $pass,
        { RaiseError => 1, PrintError => 0, AutoCommit => 1 }
    ) or die "DB connect failed: " . DBI->errstr . "\n";

    if ($inspect) {
        print "=== Table Engine / Collation Status ===\n";
        my $sth = $dbh->prepare("SHOW TABLE STATUS");
        $sth->execute();
        while ( my $row = $sth->fetchrow_hashref ) {
            printf "  %-16s engine=%-8s rows=%-10s collation=%s\n",
              $row->{Name},
              ( $row->{Engine}    // '?' ),
              ( $row->{Rows}      // '?' ),
              ( $row->{Collation} // '?' );
        }
        print "\n";

        print "=== Checking Potential $collation UNIQUE Key Collisions ===\n";
        my @collision_checks = (
            [
                'bucket_facts (fact, tidbit(200), verb)',
                qq{
                    SELECT COUNT(*) c, GROUP_CONCAT(id ORDER BY id) ids
                      FROM bucket_facts
                     GROUP BY
                       CONVERT(CAST(fact AS BINARY) USING utf8mb4) COLLATE $collation,
                       CONVERT(CAST(LEFT(tidbit, 200) AS BINARY) USING utf8mb4) COLLATE $collation,
                       CONVERT(CAST(verb AS BINARY) USING utf8mb4) COLLATE $collation
                    HAVING c > 1
                     LIMIT 25
                }
            ],
            [
                'bucket_items (what)',
                qq{
                    SELECT COUNT(*) c, GROUP_CONCAT(id ORDER BY id) ids
                      FROM bucket_items
                     GROUP BY CONVERT(CAST(what AS BINARY) USING utf8mb4) COLLATE $collation
                    HAVING c > 1
                     LIMIT 25
                }
            ],
            [
                'bucket_values (var_id, value)',
                qq{
                    SELECT COUNT(*) c, GROUP_CONCAT(id ORDER BY id) ids
                      FROM bucket_values
                     GROUP BY var_id, CONVERT(CAST(value AS BINARY) USING utf8mb4) COLLATE $collation
                    HAVING c > 1
                     LIMIT 25
                }
            ],
            [
                'genders (nick)',
                qq{
                    SELECT COUNT(*) c, GROUP_CONCAT(id ORDER BY id) ids
                      FROM genders
                     GROUP BY CONVERT(CAST(nick AS BINARY) USING utf8mb4) COLLATE $collation
                    HAVING c > 1
                     LIMIT 25
                }
            ],
        );
        for my $chk (@collision_checks) {
            my ( $label, $sql ) = @$chk;
            my $rows = eval { $dbh->selectall_arrayref( $sql, { Slice => {} } ) };
            if ($@) {
                print "  $label: check failed (possibly invalid UTF-8 bytes before cleanup): $@\n";
            } elsif (@$rows) {
                printf "  %s: %d collision group(s) found (showing up to 25):\n",
                  $label, scalar(@$rows);
                for my $r (@$rows) {
                    print "    count=$r->{c} ids=$r->{ids}\n";
                }
            } else {
                print "  $label: OK (0 collisions)\n";
            }
        }
        print "\n";
    }

    my ( $rep_fh, $amb_fh );
    if ($report_path) {
        open( $rep_fh, '>:raw', $report_path )
          or die "Can't open $report_path: $!\n";
        print {$rep_fh} "table\tid\tcolumn\tcategory\tlayers\tbefore\tafter\n";
    }
    if ($ambiguous_path) {
        open( $amb_fh, '>:raw', $ambiguous_path )
          or die "Can't open $ambiguous_path: $!\n";
        print {$amb_fh} "table\tid\tcolumn\tcategory\thex\tvalue\n";
    }

    my %apply_cats = ( double_utf8 => 1, multi_utf8 => 1 );
    $apply_cats{raw_cp1252} = 1 if $fix_cp1252;
    $apply_cats{mixed_utf8} = 1 if $fix_mixed;

    my ( $total_updated, $total_conflicts ) = ( 0, 0 );

    for my $t (@TARGETS) {
        my $table = $t->{table};
        my $pk    = $t->{pk};
        my @cols  = @{$t->{cols}};

        my %counts;
        my %samples;

        my $hex_exprs = join( ', ', map { "HEX(`$_`) AS `hex_$_`" } @cols );
        my $sth = $dbh->prepare("SELECT `$pk`, $hex_exprs FROM `$table`");
        $sth->execute();

        while ( my $row = $sth->fetchrow_hashref ) {
            my $id = $row->{$pk};
            for my $col (@cols) {
                my $hex = $row->{"hex_$col"};
                next unless defined $hex;
                my $raw = pack( 'H*', $hex );
                my ( $cat, $fixed, $layers ) = classify_bytes($raw);
                $counts{$cat}++;

                next if $cat eq 'ascii' or $cat eq 'clean_utf8';

                if ( defined $fixed and $rep_fh ) {
                    ( my $b_esc = $raw )   =~ s/[\t\r\n]/ /g;
                    ( my $a_esc = $fixed ) =~ s/[\t\r\n]/ /g;
                    print {$rep_fh}
                      "$table\t$id\t$col\t$cat\t$layers\t$b_esc\t$a_esc\n";
                }
                if ( ( $cat eq 'ambiguous' or $cat eq 'mixed_utf8' ) and $amb_fh ) {
                    ( my $v_esc = $raw ) =~ s/[\t\r\n]/ /g;
                    print {$amb_fh} "$table\t$id\t$col\t$cat\t$hex\t$v_esc\n";
                }

                if ( ( $samples{$cat} ? scalar( @{$samples{$cat}} ) : 0 ) <
                    $sample_limit )
                {
                    push @{$samples{$cat}},
                      {
                        id     => $id,
                        col    => $col,
                        raw    => $raw,
                        fixed  => $fixed,
                        hex    => $hex,
                        layers => $layers,
                      };
                }

                if ( $apply and $apply_cats{$cat} and defined $fixed ) {
                    my $ok = eval {
                        $dbh->do(
                            "UPDATE `$table` SET `$col` = ? WHERE `$pk` = ? LIMIT 1",
                            undef, $fixed, $id
                        );
                        1;
                    };
                    if ($ok) {
                        $total_updated++;
                    } else {
                        $total_conflicts++;
                        warn "SKIP $table.$col #$id (update failed, likely UNIQUE conflict): $@\n";
                    }
                }
            }
        }

        print "=== $table ===\n";
        for my $cat (qw/ascii clean_utf8 double_utf8 multi_utf8 raw_cp1252 mixed_utf8 ambiguous/) {
            printf "  %-12s %d\n", $cat, ( $counts{$cat} || 0 );
        }
        for my $cat (qw/double_utf8 multi_utf8 raw_cp1252 mixed_utf8 ambiguous/) {
            next unless $samples{$cat} and @{$samples{$cat}};
            print "  Samples ($cat):\n";
            for my $s ( @{$samples{$cat}} ) {
                ( my $before = $s->{raw} ) =~ s/[\r\n]/ /g;
                if ( defined $s->{fixed} ) {
                    ( my $after = $s->{fixed} ) =~ s/[\r\n]/ /g;
                    print "    #$s->{id} $s->{col}: $before  ==>  $after\n";
                } else {
                    print "    #$s->{id} $s->{col}: $before  [HEX: $s->{hex}]\n";
                }
            }
        }
        print "\n";
    }

    close $rep_fh if $rep_fh;
    close $amb_fh if $amb_fh;
    $dbh->disconnect();

    if ($apply) {
        print "Applied $total_updated column updates ($total_conflicts skipped due to conflicts).\n";
    } else {
        print "Dry run complete (no database changes made). Pass --apply to execute updates.\n";
    }
    return 0;
}

exit main() unless caller;
1;
