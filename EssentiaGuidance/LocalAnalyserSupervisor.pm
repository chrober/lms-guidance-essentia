package Plugins::EssentiaGuidance::LocalAnalyserSupervisor;

# Explicit trusted local supervision prototype, not registered with LMS.
# No shell, browser-controlled argv, automatic restart or scoring hooks.
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Spec;
use File::Basename qw(basename);
use File::Temp qw(tempdir);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use JSON::PP qw(decode_json);
use Carp qw(croak);

sub new {
    my ($class, $root) = @_;
    croak "Private supervisor directory required" unless defined($root) && -d $root;
    $root = abs_path($root);
    croak "Cannot resolve supervisor directory" unless defined $root;
    if ($^O ne 'MSWin32') {
        my @stat = stat($root);
        croak "Supervisor directory must be owned by this user and private"
            unless @stat && $stat[4] == $> && !($stat[2] & 0077);
    }
    return bless { root => $root, state => 'idle' }, $class;
}

sub _guard { File::Spec->catfile($_[0]->{root}, '.active-scan') }

sub start {
    my ($self, $exe, $args) = @_;
    $self->status;
    croak "An analyser process is already active" if $self->{child};
    croak "Unresolved prior scan; reconcile before starting" if -e $self->_guard || -l $self->_guard;
    croak "Absolute trusted analyser executable required"
        unless defined($exe) && File::Spec->file_name_is_absolute($exe) && -f $exe && -x $exe;
    croak "Trusted scan-features arguments required"
        unless ref($args) eq 'ARRAY' && @$args && $args->[0] eq 'scan-features';
    for my $arg (@$args) {
        croak "Invalid argument" if !defined($arg) || ref($arg) || $arg =~ /\x00/;
        croak "Supervisor owns progress, cancellation and output options"
            if $arg =~ /^--(?:progress|progress-events|progress-run-id|lms-notify-port|cancel-file|json)(?:=|$)/;
    }
    require Proc::Background;
    my $dir = tempdir('essentia-scan-XXXXXXXX', DIR => $self->{root}, CLEANUP => 0);
    my $run_id = basename($dir);
    my $events = File::Spec->catfile($dir, 'progress.jsonl');
    my $stop = File::Spec->catfile($dir, 'cancel');
    # Persistent exclusive admission guard. It survives supervisor loss.
    # Never silently delete a guard for a process we do not own/reap.
    sysopen(my $guard, $self->_guard, O_WRONLY | O_CREAT | O_EXCL, 0600)
        or croak "Cannot acquire exclusive scan guard: $!";
    print {$guard} "$run_id\n" or croak "Cannot write scan guard: $!";
    close($guard) or croak "Cannot close scan guard: $!";

    %$self = (root => $self->{root}, state => 'starting', run_id => $run_id,
        dir => $dir, events => $events, stop => $stop, started => time());
    # Never pass a single shell command string. Do not force-kill on DESTROY.
    my $child = eval { Proc::Background->new({
        stdin => undef, stdout => File::Spec->catfile($dir, 'summary.json'),
        stderr => File::Spec->catfile($dir, 'scanner.log'),
        die_upon_destroy => 0,
    }, $exe, @$args, '--progress', 'quiet', '--progress-events', $events,
        '--progress-run-id', $run_id, '--cancel-file', $stop, '--json') };
    unless ($child) {
        $self->{state} = 'unresolved_launch';
        # Keep the guard: a caller cannot assume a failed launch is safely reaped.
        croak "Analyser launch not confirmed; reconcile the run guard manually";
    }
    $self->{child} = $child;
    return $run_id;
}

sub _uint {
    my ($v) = @_;
    return defined($v) && !ref($v) && $v =~ /\A(?:0|[1-9][0-9]{0,14})\z/;
}

sub _latest_event {
    my ($self) = @_;
    return unless defined($self->{events});
    # Bounded tail, no unbounded log replay. Ignore a concurrent partial line.
    open(my $fh, '<:raw', $self->{events}) or return;
    my $size = -s $fh;
    return unless defined($size) && $size > 0;
    my $start = $size > 65536 ? $size - 65536 : 0;
    seek($fh, $start, 0) or return;
    my $data = '';
    my $n = read($fh, $data, $size - $start);
    close($fh);
    return unless defined($n) && $n > 0;
    if ($start) { $data =~ s/\A[^\n]*\n// or return; }
    my $last = rindex($data, "\n");
    return if $last < 0;
    $data = substr($data, 0, $last);
    my $line = substr($data, rindex($data, "\n") + 1);
    return if length($line) > 32768;
    my $e = eval { decode_json($line) };
    return unless ref($e) eq 'HASH'
        && defined($e->{run_id}) && !ref($e->{run_id}) && $e->{run_id} eq $self->{run_id}
        && _uint($e->{protocol_version}) && $e->{protocol_version} == 1
        && _uint($e->{sequence}) && $e->{sequence} > 0
        && _uint($e->{elapsed_seconds})
        && defined($e->{state}) && !ref($e->{state}) && $e->{state} =~ /\A(?:running|completed|completed_with_errors|failed|cancelled)\z/
        && defined($e->{phase}) && !ref($e->{phase}) && $e->{phase} =~ /\A(?:initializing|verifying_backend|verifying_profiles|selecting_sources|validating_manifest|previewing|analysing|cancelling|finished)\z/;
    return if ($e->{state} eq 'running') == ($e->{phase} eq 'finished');
    my $old = $self->{event};
    return if $old && ($old->{state} ne 'running' || $e->{sequence} <= $old->{sequence});
    my %clean = map { $_ => $e->{$_} } qw(protocol_version run_id sequence state phase elapsed_seconds);
    if (defined $e->{last_completed_track}) {
        return if ref($e->{last_completed_track}) || length($e->{last_completed_track}) > 4096;
        $clean{last_completed_track} = $e->{last_completed_track};
    }
    if (defined $e->{counters}) {
        return unless ref($e->{counters}) eq 'HASH';
        my %counts;
        for my $k (qw(catalog_tracks checked selected analyzed up_to_date retained_failed retained_unverified selection_skipped warned failed missing decoder_rejected workers)) {
            return unless _uint($e->{counters}{$k});
            $counts{$k} = 0 + $e->{counters}{$k};
        }
        for my $k (qw(limit_reached cancelled)) {
            next unless exists $e->{counters}{$k};
            return unless JSON::PP::is_bool($e->{counters}{$k});
            $counts{$k} = $e->{counters}{$k} ? 1 : 0;
        }
        $clean{counters} = \%counts;
    }
    for my $k (qw(manifest_checked manifest_total)) {
        next unless defined $e->{$k};
        return unless _uint($e->{$k});
        $clean{$k} = 0 + $e->{$k};
    }
    $self->{event} = \%clean;
}

sub _release_guard {
    my ($self) = @_;
    open(my $fh, '<', $self->_guard) or return;
    my $line = <$fh>;
    close($fh);
    if (defined($line) && $line eq "$self->{run_id}\n") {
        unlink($self->_guard) or $self->{guard_error} = 1;
    } else {
        $self->{guard_error} = 1;
    }
}

sub status {
    my ($self) = @_;
    if ($self->{child}) {
        $self->_latest_event;
        if ($self->{child}->alive) {
            $self->{state} = $self->{event} && $self->{event}{state} ne 'running' ? 'finishing'
                : $self->{stop_requested} ? 'cancelling'
                : $self->{event} ? 'running' : 'starting';
        } else {
            # alive() has already reaped or lost the process. wait() now
            # returns its cached status without blocking. Terminal event and
            # exit status must agree; exit zero alone cannot prove completion.
            my $wait = $self->{child}->wait;
            $self->_latest_event;
            delete $self->{child};
            my $terminal = $self->{event} ? $self->{event}{state} : '';
            $self->{exit_code} = defined($wait) ? $wait >> 8 : undef;
            $self->{exit_signal} = defined($wait) ? $wait & 127 : undef;
            if (!defined($wait) || $self->{exit_signal} || !$terminal || $terminal eq 'running') {
                $self->{state} = 'interrupted_or_unknown';
            } elsif (($terminal eq 'completed') == ($self->{exit_code} == 0)) {
                $self->{state} = $terminal;
            } else {
                $self->{state} = 'terminal_exit_mismatch';
            }
            $self->{ended} = time();
            $self->_release_guard;
        }
    }
    return { state => $self->{state}, running => $self->{child} ? 1 : 0,
        map { $_ => $self->{$_} } qw(run_id started ended event exit_code exit_signal guard_error) };
}

sub request_stop {
    my ($self) = @_;
    $self->status;
    return 0 unless $self->{child};
    return 1 if $self->{stop_requested};
    sysopen(my $fh, $self->{stop}, O_WRONLY | O_CREAT | O_EXCL, 0600)
        or croak "Cannot create cooperative stop marker: $!";
    close($fh) or croak "Cannot close cooperative stop marker: $!";
    $self->{stop_requested} = 1;
    return 1;
}

1;
