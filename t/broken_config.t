#!/usr/bin/env perl
# A config file which cannot be parsed must be refused, never silently ignored

use strict;
use warnings;

use Test::Most;
use File::Spec;
use File::Temp qw(tempdir);

# Keep the tester's own configuration files out of the way
BEGIN { $ENV{'HOME'} = File::Temp::tempdir(CLEANUP => 1) }

use Object::Configure;

my $dir = tempdir(CLEANUP => 1);

sub config_file {
	my ($name, $content) = @_;

	my $path = File::Spec->catfile($dir, $name);
	open(my $fh, '>:raw', $path) or die "$path: $!";
	print {$fh} $content;
	close($fh) or die "$path: $!";
	return $path;
}

sub configure {
	return Object::Configure::configure('Broken::Test', { config_file => $_[0], logger => 'NULL' });
}

my %broken = (
	'unclosed.yml' => "---\nBroken__Test:\n  - [unclosed\n   : : {{{\n",
	'indent.yaml' => "a: 1\n  b: [\n",
	'binary.yml' => "\0\1\2garbage",
	'text.yml' => "just some words\n",
	'list.yml' => "---\n- a\n- b\n",
	'cut.json' => '{"Broken__Test": {"a": 1,',
	'array.json' => '[1, 2]',
);

for my $name (sort keys %broken) {
	my $path = config_file($name, $broken{$name});
	throws_ok { configure($path) }
		qr/\ABroken::Test: \Q$path\E: config file is broken: /, "$name is refused";
}

for my $case (
	[ 'empty.yml', '' ],
	[ 'comment.yml', "# nothing yet\n" ],
	[ 'null.yml', "--- ~\n" ],
	[ 'empty.json', "{}\n" ],
) {
	lives_ok { configure(config_file(@{$case})) } "$case->[0] is not broken";
}

is(configure(config_file('bom.yml', "\xEF\xBB\xBF---\nBroken__Test:\n  colour: red\n"))->{'colour'},
	'red', 'a byte order mark is allowed');
is(configure(config_file('good.json', '{"Broken__Test": {"colour": "red"}}'))->{'colour'},
	'red', 'good JSON is read');

# A file which breaks after it was loaded must not disturb the object
{
	my $path = config_file('reload.yml', "---\nBroken__Test:\n  colour: red\n");
	my $object = bless configure($path), 'Broken::Test';
	config_file('reload.yml', $broken{'unclosed.yml'});

	my @warnings;
	local $SIG{__WARN__} = sub { push @warnings, @_ };
	local $@ = 'untouched';
	is(Object::Configure::_reload_object_config($object), 0, 'reload is refused');
	like($warnings[0], qr/config file is broken/, 'with a warning');
	is($object->{'colour'}, 'red', 'and the old settings are kept');
	is($@, 'untouched', '$@ is preserved');
}

# Text starting with '<' is XML whatever the file is called, and is left to
# Config::Abstraction (which may warn if it has no XML parser)
{
	local $SIG{__WARN__} = sub { };
	lives_ok { configure(config_file('xml.yml', "<config><colour>red</colour></config>\n")) }
		'a .yml file holding XML is not checked as YAML';
}

# Every file configure() reads is checked, not only the primary one
{
	package Broken::Parent;	## no critic (ProhibitMultiplePackages)
	package Broken::Child;	## no critic (ProhibitMultiplePackages)
	our @ISA = ('Broken::Parent');
}

subtest 'a broken ancestor file is refused' => sub {
	my $family = tempdir(CLEANUP => 1);
	my $child = File::Spec->catfile($family, 'broken-child.yml');
	my $parent = File::Spec->catfile($family, 'broken-parent.yml');
	_write($child, "---\nBroken__Child:\n  colour: red\n");
	_write($parent, $broken{'unclosed.yml'});

	throws_ok { Object::Configure::configure('Broken::Child', { config_file => $child, logger => 'NULL' }) }
		qr/\ABroken::Child: \Q$parent\E: config file is broken: /, 'named in the message';
};

subtest 'a broken universal.yml is refused' => sub {
	my $universe = tempdir(CLEANUP => 1);
	my $own = File::Spec->catfile($universe, 'broken-test.yml');
	my $universal = File::Spec->catfile($universe, 'universal.yml');
	_write($own, "---\nBroken__Test:\n  colour: red\n");
	_write($universal, $broken{'indent.yaml'});

	throws_ok { configure($own) }
		qr/\ABroken::Test: \Q$universal\E: config file is broken: /, 'named in the message';
};

subtest 'a broken file found through config_dirs is refused' => sub {
	my $elsewhere = tempdir(CLEANUP => 1);
	my $path = File::Spec->catfile($elsewhere, 'broken-test.json');
	_write($path, $broken{'cut.json'});

	throws_ok {
		Object::Configure::configure('Broken::Test', {
			config_file => 'broken-test.json',
			config_dirs => [$elsewhere],
			logger => 'NULL'
		})
	} qr/\ABroken::Test: \Q$path\E: config file is broken: /, 'named in the message';
};

subtest 'a broken file is refused with a cache, and nothing is cached' => sub {
	my $cache = Broken::HashCache->new();
	my $path = config_file('cached.yml', $broken{'unclosed.yml'});

	for my $try (1, 2) {
		throws_ok { Object::Configure::configure('Broken::Test', { config_file => $path, cache => $cache, logger => 'NULL' }) }
			qr/config file is broken/, "refused (try $try)";
	}
	is(scalar(keys %{$cache->{data}}), 0, 'the cache is empty');
};

# With no config_file, Config::Abstraction searches its default directories
# (~/.conf among them) itself.  Before, a broken file there was warned about,
# once per class in the chain, and its settings were lost.
subtest 'a broken file in a default directory is refused' => sub {
	my $conf = File::Spec->catdir($ENV{'HOME'}, '.conf');
	mkdir($conf) or die "$conf: $!" unless(-d $conf);
	my $local = File::Spec->catfile($conf, 'local.yaml');

	my @warnings;
	local $SIG{__WARN__} = sub { push @warnings, @_ };
	my $env_only = sub { Object::Configure::configure('Broken::Env', { logger => 'NULL' }) };

	_write($local, $broken{'unclosed.yml'});
	{
		local $ENV{'Broken__Env__size'} = 'large';
		throws_ok { $env_only->() } qr/\ABroken::Env: \Q$local\E: config file is broken: /,
			'with an environment variable for the class';
	}
	throws_ok { $env_only->() } qr/\ABroken::Env: \Q$local\E: config file is broken: /,
		'and without one';
	is_deeply(\@warnings, [], 'no warnings as well');

	_write($local, "---\nBroken__Env:\n  colour: red\n");
	is($env_only->()->{'colour'}, 'red', 'a sound file is read');
	is($env_only->()->{'colour'}, 'red', 'and read again');

	# A file already found sound must be checked again once it changes
	_write($local, $broken{'indent.yaml'});
	throws_ok { $env_only->() } qr/config file is broken/, 'a file which breaks later is refused';

	_write($local, "# nothing yet\n");
	lives_ok { $env_only->() } 'a file of comments is not broken';
	is_deeply(\@warnings, [], 'no warnings');

	unlink($local) or die "$local: $!";
};

sub _write {
	my ($path, $content) = @_;

	open(my $fh, '>:raw', $path) or die "$path: $!";
	print {$fh} $content;
	close($fh) or die "$path: $!";
	return $path;
}

{
	package Broken::HashCache;	## no critic (ProhibitMultiplePackages)
	sub new { return bless { data => {} }, shift }
	sub get { return $_[0]{data}{ $_[1] } }
	sub set { $_[0]{data}{ $_[1] } = $_[2]; return $_[2] }
}

done_testing();
