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

done_testing();
