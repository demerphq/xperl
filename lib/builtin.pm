package builtin 0.023;

use v5.40;

# All code, including &import, is implemented by always-present
# functions in the perl interpreter itself.
# See also `builtin.c` in perl source

__END__

=head1 NAME

builtin - Perl pragma to import built-in utility functions

=head1 SYNOPSIS

    use builtin qw(
        true false is_bool
        inf nan
        rand_bytes
        siphash siphash_1_3 siphash_2_4
        jumphash_integer jumphash_string
        weaken unweaken is_weak
        blessed refaddr reftype
        created_as_string created_as_number
        stringify
        ceil floor
        indexed
        trim
        is_tainted
        export_lexically
        load_module
        cardinal_plural_form ordinal_plural_form
        get_diagnostic_data
        package_does meta_package meta_sub
        is_class_object class_object_to_hash class_object_from_hash
    );

    use builtin ':5.40';  # most of the above

=head1 DESCRIPTION

Perl provides several utility functions in the C<builtin> package. These are
plain functions, and look and behave just like regular user-defined functions
do. They do not provide new syntax or require special parsing. These functions
are always present in the interpreter and can be called at any time by their
fully-qualified names. By default they are not available as short names, but
can be requested for convenience.

Individual named functions can be imported by listing them as import
parameters on the C<use> statement for this pragma.

The L<builtin::compat> module from CPAN provides versions of many of these
functions that can be used on Perl versions where C<builtin> or specific
functions are not yet available.

B<Warning>:  At present, many of the functions in the C<builtin> namespace are
experimental.  Calling them will trigger warnings of the
C<experimental::builtin> category.

=head2 Lexical Import

This pragma module creates I<lexical> aliases in the currently-compiling scope
to these builtin functions. This is similar to the lexical effect of other
pragmas such as L<strict> and L<feature>.

    sub classify
    {
        my $val = shift;

        use builtin 'is_bool';
        return is_bool($val) ? "boolean" : "not a boolean";
    }

    # the is_bool() function is no longer visible here
    # but may still be called by builtin::is_bool()

Because these functions are imported lexically, rather than by package
symbols, the user does not need to take any special measures to ensure they
don't accidentally appear as object methods from a class.

    package An::Object::Class {
        use builtin 'true', 'false';
        ...
    }

    # does not appear as a method
    An::Object::Class->true;

    # Can't locate object method "true" via package "An::Object::Class"
    #   at ...

Once imported, a lexical function is much like any other lexical symbol
(such as a variable) in that it cannot be removed again.  If you wish to
limit the visiblity of an imported C<builtin> function, put it inside its
own scope:

    {
      use builtin 'refaddr';
      ...
    }

=head2 Version Bundles

The entire set of builtin functions that were considered non-experimental by a
version of perl can be imported all at once, by requesting a version bundle.
This is done by giving the perl release version (without its subversion
suffix) after a colon character:

    use builtin ':5.40';

The following bundles currently exist:

    Version    Includes
    -------    --------

    :5.40      true false weaken unweaken is_weak blessed refaddr reftype
               ceil floor is_tainted trim indexed

The special C<:all> bundle imports every builtin function, including
experimental functions which are not included in a numbered bundle.

=head2 Function Optimisations

There are a number of optimisations that apply to functions in the L<builtin>
package.  If you replace or override these functions (such as by assignment
into glob references) the optimisations may not take effect.  Do so with
caution.

=head1 FUNCTIONS

=head2 true

    $val = true;

Returns the boolean truth value. While any scalar value can be tested for
truth and most defined, non-empty and non-zero values are considered "true"
by perl, this one is special in that L</is_bool> considers it to be a
distinguished boolean value.

This gives an equivalent value to expressions like C<!!1> or C<!0>.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 false

    $val = false;

Returns the boolean false value. While any non-true scalar value is
considered "false" by perl, this one is special in that L</is_bool> considers
it to be a distinguished boolean value.

This gives an equivalent value to expressions like C<!!0> or C<!1>.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 is_bool

    $bool = is_bool($val);

This function is currently B<experimental>.

Returns true when given a distinguished boolean value, or false if not. A
distinguished boolean value is the result of any boolean-returning builtin
function (such as C<true> or C<is_bool> itself), boolean-returning operator
(such as the C<eq> or C<==> comparison tests or the C<!> negation operator),
or any variable containing one of these results.

This function used to be named C<isbool>. A compatibility alias is provided
currently but will be removed in a later version.

Available starting with Perl 5.36.

=head2 inf

    $num = inf;

This function is currently B<experimental>.

Returns the floating-point infinity value. If the underlying numeric C type
does not support such a value, it throws a runtime error instead.

Available starting with Perl 5.40.

=head2 nan

    $num = nan;

This function is currently B<experimental>.

Returns the floating-point "Not-a-Number" value. If the underlying numeric C
type does not support such a value, it throws a runtime error instead.

Available starting with Perl 5.40.

=head2 rand_bytes

    $bytes = rand_bytes($count);

This function is currently B<experimental>.

Returns exactly C<$count> random bytes from the generator selected by
L<perlvar/${^RNG}>.  The result is a byte string, not a character string.
The function is intended as the common low-level interface for random-number
algorithms.  It does not make the selected generator suitable for
cryptographic use.

The default generator emits the higher-order bits of its historical
drand48-based state.  A request consumes the generator in blocks, and callers
must not rely on combining separate requests producing the same result as one
larger request.

Available starting with Perl 5.46.

=head2 siphash

    $digest = siphash($rounds, $final_rounds, $string);
    $digest = siphash($rounds, $final_rounds, $string, $seed);

This function is currently B<experimental>.

Computes SipHash with the requested number of compression and finalization
rounds. Both counts must be non-negative decimal integers. C<$string> is a byte
string. The result is exactly eight bytes, in little-endian order. Convert it
to hexadecimal for display:

    my $hex = unpack('H*', siphash_2_4('hello'));

The reverse operation, C<pack('H*', $hex)>, turns hexadecimal text into bytes.
For example, C<pack('H*', '000102030405060708090a0b0c0d0e0f')> makes the
16-byte default seed.

C<$seed> is exactly 16 bytes. When omitted, it defaults to the bytes C<00>
through C<0f>, in that order. Supply an unpredictable secret seed when using
SipHash against attacker-controlled input. The default seed produces
reproducible hashes and is public.

=head2 siphash_1_3

    $digest = siphash_1_3($string);
    $digest = siphash_1_3($string, $seed);

This experimental function computes SipHash with one compression round and
three finalization rounds. It has the same seed, input, and result format as
L</siphash>.

=head2 siphash_2_4

    $digest = siphash_2_4($string);
    $digest = siphash_2_4($string, $seed);

This experimental function computes SipHash with two compression rounds and
four finalization rounds. It has the same seed, input, and result format as
L</siphash>.

=head2 jumphash_integer

    $bucket = jumphash_integer($key, $buckets);

This function is currently B<experimental>.

Maps an unsigned 64-bit integer key to a bucket numbered from zero to
C<$buckets - 1> using jump consistent hash. The key must be a non-negative
decimal integer no greater than C<18446744073709551615>. The bucket count
must be a positive decimal integer no greater than C<2147483647>.

When the bucket count increases by one, a key either stays in its old bucket
or moves to the new bucket. The result does not depend on Perl's hash seed.

=head2 jumphash_string

    $bucket = jumphash_string($string, $buckets);

This function is currently B<experimental>.

Hashes a byte string with SipHash-2-4 using a fixed all-zero 16-byte seed,
then maps the resulting 64-bit key with L</jumphash_integer>. The bucket
count has the same range. Strings containing wide characters are rejected.
The fixed seed makes the mapping reproducible, but does not make it suitable
for adversarial hash tables or other security-sensitive hashing.

Both jump-hash functions are compatible with the corresponding numeric and
SipHash functions in C<Algorithm::ConsistentHash::JumpHash> 0.05 for valid
inputs.

=head2 get_diagnostic_data

    $metadata = get_diagnostic_data($number_or_code);

This function is currently B<experimental>.

Looks up a diagnostic by its unsigned catalog number or code string. It
returns C<undef> when the identifier is malformed or does not identify a
catalog entry. Each successful call returns a fresh hash reference.

The result includes the diagnostic's severity, kind, parameters, selectors,
and available translated template cases. Parameter metadata distinguishes
captured parameters and raw C inputs from the template parameters and
selector-only values. Template cases contain named placeholders and explicit
selector criteria. Each case's C<template_parameters> lists its dense
positional arguments in display order. C<retained_only_parameters> lists
captured parameters kept for
other cases or fallback but not supplied to this template. A complete exact
message therefore has no template arguments even when a wildcard case uses
the same captured display value. Selector entries report the selector field
width in bits as C<value_width> (8 or 16). This describes the internal
packed-key layout, not a durable selector ID. Translations are read from
registered language packs and the permanent English catalog;
the separate fallback field describes the English fallback used when a
requested language has no matching case.

The result also exposes the proposed C<class>, C<allowed_class>, C<role>,
C<category_policy>, C<grouping_role>, C<leaf_only>, and C<review_status> used
by the diagnostic hierarchy. C<dynamic_category> distinguishes warnings whose
category is selected at runtime; their class policy uses the runtime warning
category's lowest common ancestor while preserving the exact category list.

The function reads catalog data directly without loading language packs.
Use C<use XPerl::DiagPack qw(all)> to inspect all installed translations. It does
not emit or render a diagnostic, and changing the returned data does not
change a catalog.

=head2 weaken

    weaken($ref);

Weakens a reference. A weakened reference does not contribute to the reference
count of its referent. If only weakened references to a referent remain, it
will be disposed of, and all remaining weak references to it will have their
value set to C<undef>.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 unweaken

    unweaken($ref);

Strengthens a reference, undoing the effects of a previous call to L</weaken>.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 is_weak

    $bool = is_weak($ref);

Returns true when given a weakened reference, or false if not a reference or
not weak.

This function used to be named C<isweak>. A compatibility alias is provided
currently but will be removed in a later version.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 blessed

    $str = blessed($ref);

Returns the package name for an object reference, or C<undef> for a
non-reference or reference that is not an object.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 refaddr

    $num = refaddr($ref);

Returns the memory address for a reference, or C<undef> for a non-reference.
This value is not likely to be very useful for pure Perl code, but is handy as
a means to test for referential identity or uniqueness.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 reftype

    $str = reftype($ref);

Returns the basic container type of the referent of a reference, or C<undef>
for a non-reference. This is returned as a string in all-capitals, such as
C<ARRAY> for array references, or C<HASH> for hash references.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 created_as_string

    $bool = created_as_string($val);

This function is currently B<experimental>.

Returns a boolean representing if the argument value was originally created as
a string. It will return true for any scalar expression whose most recent
assignment or modification was of a string-like nature - such as assignment
from a string literal, or the result of a string operation such as
concatenation or regexp. It will return false for references (including any
object), numbers, booleans and undef.

It is unlikely that you will want to use this for regular data validation
within Perl, as it will not return true for regular numbers that are still
perfectly usable as strings, nor for any object reference - especially objects
that overload the stringification operator in an attempt to behave more like
strings. For example

    my $val = URI->new( "https://metacpan.org/" );

    if( created_as_string $val ) { ... }    # this will not execute

Available starting with Perl 5.36.

=head2 created_as_number

    $bool = created_as_number($val);

This function is currently B<experimental>.

Returns a boolean representing if the argument value was originally created as
a number. It will return true for any scalar expression whose most recent
assignment or modification was of a numerical nature - such as assignment from
a number literal, or the result of a numerical operation such as addition. It
will return false for references (including any object), strings, booleans and
undef.

It is unlikely that you will want to use this for regular data validation
within Perl, as it will not return true for regular strings of decimal digits
that are still perfectly usable as numbers, nor for any object reference -
especially objects that overload the numification operator in an attempt to
behave more like numbers. For example

    my $val = Math::BigInt->new( 123 );

    if( created_as_number $val ) { ... }    # this will not execute

While most Perl code should operate on scalar values without needing to know
their creation history, these two functions are intended to be used by data
serialisation modules such as JSON encoders or similar situations, where
language interoperability concerns require making a distinction between values
that are fundamentally stringlike versus numberlike in nature.

Available starting with Perl 5.36.

=head2 stringify

    $str = stringify($val);

This function is currently B<experimental>.

Returns a new plain perl string that represents the given argument.

When given a value that is already a string, a copy of this value is returned
unchanged. False booleans are treated like the empty string.

Numbers are turned into a decimal representation. True booleans are treated
like the number 1.

References to objects in classes that have L<overload> and define the C<"">
overload entry will use the delegated method to provide a value here.

Non-object references, or references to objects in classes without a C<"">
overload will return a string that names the underlying container type of
the reference, its memory address, and possibly its class name if it is an
object.

Available starting with Perl 5.40.

=head2 ceil

    $num = ceil($num);

Returns the smallest integer value greater than or equal to the given
numerical argument.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 floor

    $num = floor($num);

Returns the largest integer value less than or equal to the given numerical
argument.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 cede

    cede;

Give other ready tasks a scheduling opportunity, then resume the current
execution. This operation accepts no arguments, creates no timer and waits
for no external event. It returns C<undef> in scalar context or an empty list
in list context. A lone runnable task may resume immediately.

C<use async> and C<use xperl> import C<cede>. Ordinary helpers can import it
with C<use builtin 'cede'>. It requires the owning task dispatcher and cannot
suspend through a native callback or synchronous C<defer> cleanup.

In a generator called from a task, C<cede> schedules other work without
yielding an application value. C<yield>, including an empty C<yield;>, is
reserved for sending generator values to the caller. A zero-duration task
delay remains a timer operation. See L<perlasync>.

=head2 collect

    my $values = await collect($first_task, $second_task);
    my $named = await collect(%tasks_by_name);

For a list or array of tasks, returns a task equivalent to
C<XPerl::Task-E<gt>all(@tasks)>. Awaiting it
produces an array reference containing every saved value in input order.
An empty list contributes no elements. An array reference contributes one.
The inputs may execute concurrently. An empty input produces an empty
array reference.
An input failure fails the collection without cancelling other inputs.

For a hash of tasks, awaiting the collection produces a hash reference
with the same keys and each task replaced by its scalar result (the last
saved element, or C<undef> for an empty list). Keys and
task inputs are captured when C<collect> is called. An empty hash produces
an empty hash reference.

A direct call passes a leading array or hash variable by reference.
Other argument expressions receive list context in every position.
Explicit array and hash references work too. Calls through a coderef do
not apply prototypes, so pass references explicitly in that form.

C<collect> does not await its result. C<use async> and C<use xperl> import
it. See L<XPerl::Task/Collecting results> for the collection's full contract.

=head2 run

    my $value = run($task);

Drives an experimental C<XPerl::Task> and returns its saved values in
the caller's context, or raises its exception. With a direct async call,
C<my @items = run(f())> gives the body list context and C<my $n = run(f())>
gives it scalar context. The default driver handles task dependencies and
timers. It rejects nested invocations. See L<XPerl::Task> for ownership,
cancellation and suspension rules.

=head2 iter

    use builtin 'iter';
    no warnings 'experimental::builtin';

    for (iter($generator)) {
        say $_;
        last if $_ > 100;
    }

    my @lengths = map { length } iter(sub { scalar readline $fh }, undef);

Gives the items of a source. Written directly in the list of a C<for>
loop, C<iter> supplies its items one at a time as the loop reaches them,
so the loop behaves as if the items had been written there, without
collecting them first:

    for my $line ($header, iter($reader), $footer) { ... }

The list may hold several C<iter> calls and ordinary items, and the rows of
a multi-variable loop may span them. C<map> and C<grep> pull one item at a
time when C<iter> is their only input. Anywhere else in list context, such
as a function's arguments, C<iter> collects every item at once, except that
a list assignment to a fixed number of scalars takes only as many as it
needs. An C<iter> under C<reverse> or C<indexed> is collected first too.

C<iter> can only be used in list context. Using it as a scalar, as in
C<my $x = iter($source)>, or for nothing at all, is a compile-time error.
A sub that returns C<iter($source)> must be called in list context too, or
it throws an exception.

C<last> stops pulling immediately. C<next> advances to the next item, and
C<redo> repeats the current item.

With one argument, the source can be any callable. A plain one, such as
C<iter(sub { ... })>, is called in list context until it returns an empty
list. It can return several values at once, and any value, including
C<undef>, is an ordinary one. Values left over when the consumer stops early
are lost.

If the source is an L<iterator>, such as a generator, its lifecycle state
says when it has ended instead. An empty yield is skipped, and
C<undef>, C<0>, and the empty string are ordinary values. A generator may
yield several values at once. Those values are kept until they have been
consumed, so when a loop stops early, a later C<iter> on the same iterator
continues with them. What a generator returns when it ends is its result
and not an item: the loop does not see it. A direct call to the generator,
or a C<yield_from> in another generator, does. The same goes for what a
hand-written iterator returns from the call which marks it completed. Once
the loop is over, C<< $it->result >> gives it.

Inside a task, the producer can await or C<cede> while supplying an item,
whether to a C<for> loop, a C<map> or a C<grep> or to anything which
collects the items. The pending pull is kept until the task is resumed or
cancelled. Calling C<iter> by reference, as in C<&$ref($source)>, does not
allow that. Multi-variable loops bind each variable
before pulling the next item and pad incomplete rows with C<undef>. Outside
a task, items must be immediately available. Native callbacks cannot
suspend an enclosing native call. See L<perlasync/GENERATORS>.

An object which is not itself an iterator can say what iterating over it
means by having an C<ITER> method. C<iter($object)> calls it with no
arguments, each time, and uses what it returns as the source.
L<XPerl::Task::Channel> does this, so C<iter($channel)> supplies the items
sent to a channel until it is closed.

With a second argument, the sequence also ends when a result matches that
stop value, which is not returned. Comparison uses C<equ>: defined values
use string equality, including the usual overloads, and C<undef> matches
only C<undef>. An object's C<CALL> method takes precedence over calling it as C<$source-E<gt>()>.
Code references and objects with C<&{}> overloading use the latter form.
A plain callable given a stop value is called in scalar context, and only
that value ends it. An iterator is still called in list context, and ends at
the stop value or with its own lifecycle, whichever comes first.

The source is called from within the consuming op, inside a task as much
as outside one. It cannot leave with C<next>, C<last> or C<redo> for a
loop outside itself: that fails with "Label not found" or "Can't "last"
outside a loop block", as it does in a C<sort> block.

See L<perliterator>. C<iter> does not make C<map> or C<grep> return a lazy result:
list context collects the output, while scalar context returns its count.

This function is experimental and is not included in Perl version bundles.
C<use xperl> imports it along with the other builtins.

=head2 indexed

    @ivpairs = indexed(@items)

Returns an even-sized list of number/value pairs, where each pair is formed
of a number giving an index in the original list followed by the value at that
position in it.  I.e. returns a list twice the size of the original, being
equal to

    (0, $items[0], 1, $items[1], 2, $items[2], ...)

Note that unlike the core C<values> function, this function returns copies of
its original arguments, not aliases to them. Any modifications of these copies
are I<not> reflected in modifications to the original.

    my @x = ...;
    $_++ for indexed @x;  # The @x array remains unaffected

This function is primarily intended to be useful combined with multi-variable
C<foreach> loop syntax; as

    foreach my ($index, $value) (indexed LIST) {
        ...
    }

In scalar context this function returns the size of the list that it would
otherwise have returned, and provokes a warning in the C<scalar> category.

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 trim

    $stripped = trim($string);

Returns the input string with whitespace stripped from the beginning
and end. trim() will remove these characters:

" ", an ordinary space.

"\t", a tab.

"\n", a new line (line feed).

"\r", a carriage return.

and all other Unicode characters that are flagged as whitespace.
A complete list is in L<perlrecharclass/Whitespace>.

    $var = "  Hello world   ";            # "Hello world"
    $var = "\t\t\tHello world";           # "Hello world"
    $var = "Hello world\n";               # "Hello world"
    $var = "\x{2028}Hello world\x{3000}"; # "Hello world"

C<trim> is equivalent to:

    my $trimmed = $str =~ s/\A\s+//ur =~ s/\s+\z//ur;

Available starting with Perl 5.36. Since Perl 5.40, it is no longer
experimental and it is included in the 5.40 and higher builtin version
bundles.

=head2 is_tainted

    $bool = is_tainted($var);

Returns true when given a tainted variable.

Available starting with Perl 5.38.

=head2 export_lexically

    export_lexically($name1, $ref1, $name2, $ref2, ...)

This function is currently B<experimental>.

Exports new lexical names into the scope currently being compiled. Names given
by the first of each pair of values will refer to the corresponding item whose
reference is given by the second. Types of item that are permitted are
subroutines, and scalar, array, and hash variables. If the item is a
subroutine, the name may optionally be prefixed with the C<&> sigil, but for
convenience it doesn't have to. For items that are variables the sigil is
required, and must match the type of the variable.

    export_lexically func    => \&func,
                     '&func' => \&func;  # same as above

    export_lexically '$scalar' => \my $var;

Z<>

    # The following are not permitted
    export_lexically '$var' => \@arr;   # sigil does not match
    export_lexically name => \$scalar;  # implied '&' sigil does not match

    export_lexically '*name' => \*globref;  # globrefs are not supported

This must be called at compile time; which typically means during a C<BEGIN>
block. Usually this would be used as part of an C<import> method of a module,
when invoked as part of a C<use ...> statement.

Available starting with Perl 5.38.

=head2 load_module

    load_module($module_name);

This function is currently B<experimental>.

Loads a named module from the inclusion paths (C<@INC>).  C<$module_name> must
be a string that provides a module name.  It cannot be omitted, and providing
an invalid module name will result in an exception.  Not providing any argument
results in a compilation error.  Returns the loaded module's name on success.

The effect of C<load_module>-ing a module is mostly the same as C<require>-ing,
down to the same error conditions when the module does not exist, does not
compile, or does not evaluate to a true value.  See also
L<the C<module_true> feature|feature/"The 'module_true' feature">.

C<load_module> can't be used to require a particular version of Perl, nor can
it be given a bareword module name as an argument.

Available starting with Perl 5.40.

=head2 cardinal_plural_form

    $form = cardinal_plural_form($language, $n);

This function is currently B<experimental>.

Returns the grammatical cardinal plural category for the unsigned integer
C<$n> in C<$language>. Cardinal rules describe quantities, such as "1 error"
and "2 errors". The result is one of C<zero>, C<one>, C<two>, C<few>, C<many>,
or C<other>. These names describe language-specific grammar, not fixed
numeric ranges. For example, English maps 0 to C<other>, French maps 0 to
C<one>, and Persian maps both 0 and 1 to C<one>.

C<$language> accepts a canonical CLDR language code or a code-based locale
identifier, such as C<en>, C<fil>, C<en-US>, C<en_US.UTF-8>, or C<sr-Latn-RS>.
Tag matching is case-insensitive. Underscores are treated as hyphens, and
POSIX encoding and modifier suffixes are removed. The script modifiers
C<@latin> and C<@cyrillic> select C<Latn> and C<Cyrl> when no script is present.
Lookup uses the most specific available rule, including CLDR's regional
plural overrides. A script subtag does not hide a regional rule. Lookup
then removes trailing subtags. For example, C<pt-AO>
uses the European Portuguese cardinal rule, while C<pt-BR> uses C<pt>.

Every language represented by the retained CLDR plural data is available
without loading modules, including in miniperl. Diagnostic pack registration
and replacement do not affect these queries. C<C> and C<POSIX> locales use
English. An unsupported, undefined, or malformed language returns C<undef>.
The function does not resolve C<auto> or fall back to English for unknown
languages. Legacy locale aliases and Windows display-name locale strings
are not resolved.

C<$n> must be an unsigned integer or a decimal digit string within the
interpreter's unsigned integer range. Fractional, negative, undefined, and
reference values throw an exception. The rule calculation uses integer
arithmetic and does not allocate temporary objects.

Diagnostic-specific exact-number overrides and wildcard fallback belong to
template selection, not this function. In diagnostic configuration, write
exact numbers as C<"0"> or C<"21"> without an equals sign. C<other> is a real
category and is distinct from the C<*> wildcard.

=head2 ordinal_plural_form

    $form = ordinal_plural_form($language, $n);

This function is currently B<experimental>.

Uses ordinal rules for positions, such as "1st", "2nd", "3rd", and "4th".
The arguments, possible results, and unsupported-language behavior are the
same as L</cardinal_plural_form>, but the mapping is independent. English
maps 21 to C<one> under ordinal rules and to C<other> under cardinal rules.
Known languages with no explicit ordinal rule use the CLDR default C<other>.

Both functions implement integer rules from the retained CLDR 49 definitions.
They do not provide a general CLDR or MF2 implementation.

=head2 package_does

    package_does($package_or_object, $role)

This experimental builtin performs the core role-composition check without
dispatching the object's C<does> or C<DOES> methods.  It is the
authoritative implementation used by the default C<does> method of
classes and roles declared with the class feature.

=head2 meta_package

    use builtin 'meta_package';
    no warnings 'experimental::builtin';

    my $pkg = meta_package('My::App');
    say $pkg->name;
    say for $pkg->symbols('&');
    my $config = $pkg->symbol('%CONFIG');

I<Since XPerl 5.45.6. Experimental.>

Returns an C<XPerl::Meta::Package> mirror for a package name, a blessed
reference, or a reference to a named symbol table such as C<\%My::App::>.
An absent package or an ordinary unblessed hash reference returns
C<undef>. A lookup by name does not create a package. You can call
C<builtin::meta_package> before loading C<builtin>. The mirror methods
become available when the first mirror is created.

=over 4

=item C<< $pkg->name >>

Returns the symbol table's canonical name, even if you obtained the
mirror through an alias.

=item C<< $pkg->is_current >>

Returns true if looking up the canonical name still finds the same
symbol table. A mirror keeps its original table and can read its local
slots after deletion or replacement. A surviving alias does not keep
the canonical name current.

=item C<< $pkg->packages >>

Returns the names of immediate child packages, including aliases. A
recursive walk can compare mirrors with C<==> to detect revisits.

=item C<< $pkg->symbols >>, C<< $pkg->symbols($slot) >>

Returns the names of local symbol slots. Pass C<$>, C<@>, C<%>, C<&>,
C<IO::>, or C<FORMAT::> to list just one kind. Symbol names include
their slot prefix, such as C<$OUT>, C<IO::OUT>, and C<FORMAT::REPORT>.
Inherited code cached in a local glob does not count as a local code
slot. Enumeration preserves an active C<each> on the symbol table.

=item C<< $pkg->symbol($name) >>

Returns an ordinary reference to the named local slot, or C<undef> if
it is absent. An explicit code lookup can materialize an existing
compact constant or forward declaration to return its code reference.

=item C<< $pkg->overloads >>

Returns the operators for which the package installs a local handler.
A handler specified by method name counts. Inherited handlers and the
C<fallback> setting are outside the list.

=item C<< $pkg->sub($name) >>, C<< $pkg->subs >>

Returns a mirror for the named local sub, or C<undef> when absent.
C<subs> returns mirrors sorted by binding name, or their count in
scalar context. Local bindings include imports, constants and
forward declarations. See L</meta_sub> for the mirror methods.

=item C<< $pkg->kind >>, C<< $pkg->is_sealed >>

C<kind> returns C<class>, C<role>, or C<package> according to its
declaration. C<is_sealed> reports whether a native definition has
sealed. It returns false for a plain package.

=item C<< $pkg->superclasses >>, C<< $pkg->mro >>

C<superclasses> returns the names in the package's C<@ISA>, in their
declared order. C<mro> returns the DFS or C3 linearization with
the package itself first. A missing ancestor can appear by name
without creating its package. Inspection of an MRO supplied by a
third-party algorithm throws a structured diagnostic.
Queries that read parent names do not run tied array hooks. They
throw a structured diagnostic if getting a parent name would
require invoking overloaded stringification.

=item C<< $pkg->subclasses >>, C<< $pkg->all_subclasses >>

Returns the names of direct subclasses or all descendants recorded
in the interpreter's reverse inheritance index. The index covers
loaded inheritance relationships. Implicit inheritance from
C<UNIVERSAL> does not create an entry.

=item C<< $pkg->class_evidence >>, C<< $pkg->looks_like_class >>

Returns the tags that apply, in this order. C<declared> means a
native class declaration. C<isa> means there are entries in C<@ISA>.
C<subclassed> means the reverse index records descendants. The
C<constructor>, C<overload>, and C<destructor> tags report whether
passive resolution finds C<new>, the overload marker C<((>, or
C<DESTROY>. The lookup uses installed bindings and skips method
cache entries.

C<looks_like_class> is true for a non-role package with any evidence.
It is a heuristic. Both of these packages qualify because they
provide C<new>:

    package Counter {
        sub new { bless { n => 0 }, shift }
        sub inc { $_[0]{n}++ }
    }

    package Utility {
        use Exporter 'import';
        our @EXPORT = qw(new);
        sub new { 'new utility value' }
    }

The test can recognize a hand-written class before it has instances.
A utility can give the same answer. The interpreter keeps no blessing
history for this query.

=item C<< $pkg->method($name) >>, C<< $pkg->methods >>

Returns an C<XPerl::Meta::Method> for a local binding, or C<undef>
when absent. The local view of a native class or role includes its
declared, composed and generated methods. For a plain package it
includes local compact declarations and subs whose own package is
the inspected package. A sub imported from another package can be
callable as a method and still be outside this local view.

=item C<< $pkg->find_method($name) >>, C<< $pkg->all_methods >>

Finds the effective binding in method resolution order, including
imports and installed bindings in C<UNIVERSAL> and its ancestors.
An installed C<AUTOLOAD> can be found by its own name. An arbitrary
name supplied only through C<AUTOLOAD> has no binding to inspect.
These queries require the package's canonical name to be current.
They inspect inheritance passively whenever the lookup needs it.

=item C<< $pkg->field($name) >>, C<< $pkg->fields >>, C<< $pkg->all_fields >>

C<field> takes a field name with its sigil, such as C<'$size'>, and
returns the local declaration or C<undef>. C<fields> includes composed
declarations and explicit C<:inherited> aliases. C<all_fields> describes
the viewed layout in slot order and reports the original declaration
once per slot. Distinct private fields can have the same name.

=item C<< $pkg->roles >>, C<< $pkg->all_roles >>

Returns sorted names of direct native role compositions or of all
native roles fulfilled through composition and inheritance. The
latter uses the nominal rules of infix C<does>, without calling a
user-defined C<DOES>.

=item C<< $pkg->required_methods >>, C<< $pkg->adjust_blocks >>

C<required_methods> returns the visible requirements as Method
mirrors, sorted by binding name. C<adjust_blocks> returns Sub mirrors
for locally installed ADJUST blocks in installation order, including
blocks installed by role composition.

=back

C<==> and C<!=> compare symbol table identity. C<eq> compares the
string description, such as C<XPerl::Meta::Package(My::App)>.

C<packages>, C<symbols>, and C<overloads> sort their results by name
in list context and return the number of results in scalar context.
The inheritance queries and C<class_evidence> also return counts in
scalar context. Subclass names are sorted. C<mro>, C<subclasses>,
C<all_subclasses>, and C<class_evidence> require a current canonical
package name, as does C<looks_like_class> when it checks evidence.
The field, role, requirement and ADJUST lists also return counts in
scalar context.

=head3 Method mirrors

A Method's C<name> is its binding key, C<owner> is the name of the
package holding that binding, and C<origin> is the declaration's
package or role. C<sub> returns the mirror of the bound code. Method
equality includes owner stash identity, key, and Sub identity.
For example, the generated C<new> and C<CONSTRUCT> can be two
different Methods for the same Sub.

C<is_generated> reports a native binding generated by the core.
C<accessor_kind> returns C<reader> or C<writer> for a generated field
accessor, one kind per installed binding. It returns C<undef> for
other bindings. C<is_required> reports a role requirement.
C<field> describes the declaration bound to a generated field accessor
in its native layout. For other Methods it returns C<undef>.

C<is_current> tests whether the owner still owns its canonical
package name and still binds that key to the same Sub. Changing
the viewing package's inheritance can make a fresh C<find_method>
return another owner while the previous Method stays current in
its own owner. A stale Method can still describe its retained Sub.

C<methods> and C<all_methods> return mirrors sorted by binding name
in list context and counts in scalar context.

=head3 Field mirrors

A Field describes a declaration. C<name> includes the sigil, and
C<viewing_class> is the name of the package whose layout was requested.
C<origin> is the original declaring class or role. C<storage_owner> is
the class that allocated the slot and is C<undef> when inspecting a
role in isolation. C<is_private> reports the declaration's privacy.
C<is_inherited> reports an explicit C<:inherited> alias.

C<param_name> returns the constructor parameter name or C<undef>.
C<has_default> reports a declared initializer, including an explicit
default of C<undef>. C<default_mode> returns C<'='>, C<'//='> or
C<'||='> for an initializer and C<undef> when absent. C<accessors>
returns Method mirrors in binding name order, or their count in
scalar context.

    role Sized { field $size :param :reader = undef }
    class Box :does(Sized) { }
    class LabelledBox :isa(Box) {
        field $size :inherited :reader(label_size);
    }

C<< meta_package('LabelledBox')->field('$size') >> describes the alias,
with viewing class C<LabelledBox>, origin C<Sized> and storage owner
C<Box>. Its accessor is C<label_size> and it declares no default.
C<all_fields> on C<LabelledBox> describes the original slot, with the
C<size> accessor and an explicit default of C<undef>. The copied
metadata remains available while a Field mirror is retained. Field
equality includes the viewing stash, declaring stash, declaration
facts and the storage slot when allocated.

=head2 meta_sub

    use builtin 'meta_sub';
    no warnings 'experimental::builtin';

    my $sub = meta_sub(\&My::App::run);
    say $sub->fullname;
    say $sub->line if defined $sub->line;

I<Since XPerl 5.45.6. Experimental.>

Returns an C<XPerl::Meta::Sub> mirror for a code reference. You can
also find a mirror for an existing name with C<< $pkg->sub($name) >>.

=over 4

=item C<name>, C<package>, C<fullname>

Returns the sub's own name and package. An import can have a local
binding name that differs from the name of the sub it refers to.

=item C<file>, C<line>

Returns the first executable statement's source file and line when
available. With no statement location, C<file> can still report
the CV's file. Either value may be C<undef>.

=item C<code>

Returns the code reference. A mirror of a CV holds on to it across
rebinding. Changes made to that same CV can change its body.
For a compact constant or forward declaration, C<code> can materialize
the original binding. It throws a stale-binding diagnostic when it
cannot establish that the binding is still the original.

=item C<prototype>, C<attributes>

C<prototype> returns the prototype string, or C<undef> if there is
none. C<attributes> returns the core attributes in list context and
their count in scalar context. It does not call attribute hooks.

=item C<is_async>, C<is_multi>, C<is_method>, C<is_predicate>, C<is_lexical>, C<is_anon>, C<is_xs>, C<is_constant>, C<is_lvalue>, C<has_body>

Returns facts about the declaration and its body. A forward
declaration has no body until filled. An async factory reports
the implementation flags and source of its Perl body. C<code>
returns the factory if that was the supplied reference.

=back

C<==> and C<!=> compare CV or retained compact binding identity.
C<eq> compares the string description, such as
C<XPerl::Meta::Sub(My::App::run)>.

=head3 Signature and Parameter mirrors

C<< $sub->signature >> returns an C<XPerl::Meta::Signature> for a
sub's declared signature, including an explicit C<()>. It follows an
async factory to its body. A multisub or XS sub, or a sub declared
without a signature, returns C<undef>.

C<min_args> and C<max_args> count positional arguments supplied by the
caller, excluding a method's implicit invocant. Either kind of slurpy
parameter leaves C<max_args> undefined. A slurpy hash also requires an
even tail. Named parameters have separate requirements. For example,
C<sub fetch (:$key)> has positional bounds of zero and requires a
C<key> pair.

C<params> returns C<XPerl::Meta::Parameter> mirrors in declaration
order, or their count in scalar context. Each Parameter has a zero-based
C<index>, a C<sigil> and a C<kind> of C<positional>, C<named> or
C<slurpy>. C<name> includes the sigil and is C<undef> for an unnamed
placeholder. C<is_required> reports a required positional or named
parameter. C<default_mode> returns C<'='>, C<'//='> or C<'||='> for a
declared default, and C<undef> when absent.

C<text> describes a signature as C<($item, :$mode = ...)>.
Inspection copies the metadata and substitutes C<...> for default
expressions without evaluating them. Signature mirrors compare equal
when they describe the same Sub and have the same copied facts.
Parameter equality includes the signature and the parameter index.

=head3 Clause mirrors

C<< $sub->clauses >> returns C<XPerl::Meta::Clause> mirrors for the
multisub's source clauses in declaration order. It returns their count
in scalar context. For an async multisub, the factory describes the
body's clauses. Other subs have an empty clause list.

Each Clause reports its zero-based C<index>, the retained C<sub>, and
the clause header's C<file> and C<line> when available. C<has_guard>
reports whether a guard was declared. C<bindings> lists capture names
with their sigils, sorted by name, or returns their count in scalar
context. Pins and lexicals introduced by the body are outside this
list.

C<min_args> and C<max_args> describe the structural arity of the
head without a method's invocant. For an open head such as C<($item,
...)>, the minimum is known and the maximum is undefined. When the
arity is unknown, both bounds are undefined. Patterns and guards can
narrow which arguments a clause accepts. Inspecting a clause leaves
such expressions unevaluated. L<B::Deparse> can reconstruct code when
a tool needs text.

A Clause keeps a copy of these facts even when the Sub's body changes.
C<==> tests Sub identity, clause index and the copied description.

=head2 is_class_object

    is_class_object($value)

Returns true when the value is a blessed reference with attached modern
class storage. This does not call object methods or inspect the package name.

=head2 class_object_to_hash

    class_object_to_hash($object)

Returns a shallow live description of the object:

    { '$self' => $object,
      Parent => { '$value' => 1 }, Child => { '$value' => 2 } }

C<$self> is the actual blessed reference, with its existing class storage and
ordinary payload. Original field entries are keyed first by storage-owner
class, then by sigiled field name. Roles use their consuming class as owner.
Inherited aliases add no entries. Classes with no original fields are omitted;
a fieldless object has only C<$self>. Field scalar slots and aggregate values
are shared with the object. This is a live view, not an independent copy.
Serializers that follow references can encounter shared values and cycles,
including through C<$self>. The conversion rejects a layout with distinct
storage owners that have the same class name.

=head2 class_object_from_hash

    class_object_from_hash($snapshot)
    class_object_from_hash($hashref, $classname)
    class_object_from_hash($hashref, $classname, $payload_reference)

The one-argument form reads the blessed reference in C<$snapshot-E<gt>{'$self'}>
and attaches the owner fields to that same referent, bypassing constructors.
Its blessing supplies the effective class. A live object with initialized
storage is returned unchanged after validating the supplied owner buckets and
field types. Initialization or release in progress is rejected. This form
never replaces existing initialized storage.

Every class that owns original storage requires a hash-reference bucket under
its class name. Empty and alias-only classes require no bucket. The owner key
distinguishes same-named fields in different classes. Original field scalar
slots and aggregate referents are installed directly, preserving aliases.
An omitted scalar field starts as writable C<undef>. Aggregate fields
require references of the corresponding type.

The two-argument form creates a new undef scalar referent blessed into the
specified class, sharing the supplied field entries. The optional third
argument instead supplies an unblessed reference whose identity and contents
are preserved. These forms ignore a snapshot's C<$self> entry. A conventional
descendant of a modern class is accepted. Invalid fields are rejected before
blessing the supplied payload.

=head1 SEE ALSO

L<perlop>, L<perlfunc>, L<perlmeta>, L<Scalar::Util>, L<builtin::compat>
