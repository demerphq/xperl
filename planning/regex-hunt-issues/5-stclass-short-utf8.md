Title: Assertion failure in S_find_byclass when a UTF-8 string is too short to match

Module:

**Description**

DEBUGGING builds fail an assertion in `S_find_byclass()` when a start
class search begins too close to the end of a UTF-8 string. Before the
search, `regexec_flags()` checks in bytes that the string is long enough
for the minimum match length, then moves the end of the search back by
that length in characters. With multi-byte characters near the end, the
new end lands before the start of the search.

Non-DEBUGGING builds give the right answer. The assertion comes from
a02324bb8a ("embed.fnc: Add EPTRQ constraints", 5.43.4).

**Steps to Reproduce**

```
$ ./perl -e 'my $s = "x\x{212a}b"; pos($s) = 1;
    print $s =~ /[ac].../g ? "match\n" : "no match\n"'
perl: regexec.c:2569: S_find_byclass: Assertion `s <= strend' failed.
Aborted (core dumped)
```

**Expected behavior**

It should print `no match`, as 5.42.2 DEBUGGING builds and non-DEBUGGING
builds do. 5.43.11 and blead DEBUGGING builds abort.

I have a fix with tests and will open a pull request.

**Perl configuration**
<!-- Please paste `perl -V` output just below. -->
<details>

```
Summary of my perl5 (revision 5 version 45 subversion 6) configuration:
   
  Platform:
    osname=linux
    osvers=7.0.0-43-generic
    archname=x86_64-linux-thread-multi
    uname='linux oncidium 7.0.0-43-generic #43~24.04.1-ubuntu smp preempt_dynamic sat oct 31 06:52:47 utc 2 x86_64 x86_64 x86_64 gnulinux '
    config_args='-Dusethreads -Doptimize=-g3 -ggdb3 -d -Dusedevel -Dcc=ccache gcc -Dld=gcc -DDEBUGGING -des -Accflags=-DPERL_RC_STACK'
    hint=recommended
    useposix=true
    d_sigaction=define
    useithreads=define
    usemultiplicity=define
    use64bitint=define
    use64bitall=define
    uselongdouble=undef
    usemymalloc=n
    default_inc_excludes_dot=define
  Compiler:
    cc='gcc'
    ccflags ='-D_REENTRANT -D_GNU_SOURCE -DPERL_RC_STACK -fwrapv -DDEBUGGING -fno-strict-aliasing -pipe -fstack-protector-strong -I/usr/local/include -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64'
    optimize='-g3 -ggdb3'
    cppflags='-D_REENTRANT -D_GNU_SOURCE -DPERL_RC_STACK -fwrapv -DDEBUGGING -fno-strict-aliasing -pipe -fstack-protector-strong -I/usr/local/include'
    ccversion=''
    gccversion='13.3.0'
    gccosandvers=''
    intsize=4
    longsize=8
    ptrsize=8
    doublesize=8
    byteorder=12345678
    doublekind=3
    d_longlong=define
    longlongsize=8
    d_longdbl=define
    longdblsize=16
    longdblkind=3
    ivtype='long'
    ivsize=8
    nvtype='double'
    nvsize=8
    Off_t='off_t'
    lseeksize=8
    alignbytes=8
    prototype=define
  Linker and Libraries:
    ld='gcc'
    ldflags =' -fstack-protector-strong -L/usr/local/lib'
    libpth=/usr/local/lib /usr/lib/x86_64-linux-gnu /usr/lib /usr/lib64
    libs=-lpthread -ldb -ldl -lm -lcrypt -lutil -lc
    perllibs=-lpthread -ldl -lm -lcrypt -lutil -lc
    libc=/lib/x86_64-linux-gnu/libc.so.6
    so=so
    useshrplib=false
    libperl=libperl.a
    gnulibc_version='2.39'
  Dynamic Linking:
    dlsrc=dl_dlopen.xs
    dlext=so
    d_dlsymun=undef
    ccdlflags='-Wl,-E'
    cccdlflags='-fPIC'
    lddlflags='-shared -g3 -ggdb3 -L/usr/local/lib -fstack-protector-strong'


Characteristics of this binary (from libperl): 
  Compile-time options:
    DEBUGGING
    HAS_LONG_DOUBLE
    HAS_STRTOLD
    HAS_TIMES
    MULTIPLICITY
    PERLIO_LAYERS
    PERL_COPY_ON_WRITE
    PERL_HASH_FUNC_SIPHASH13
    PERL_HASH_USE_SBOX32
    PERL_MALLOC_WRAP
    PERL_OP_PARENT
    PERL_PRESERVE_IVUV
    PERL_RC_STACK
    PERL_REGEX_OCTET_TRIE
    PERL_TRACK_MEMPOOL
    PERL_USE_DEVEL
    PERL_USE_SAFE_PUTENV
    USE_64_BIT_ALL
    USE_64_BIT_INT
    USE_ITHREADS
    USE_LARGE_FILES
    USE_LOCALE
    USE_LOCALE_COLLATE
    USE_LOCALE_CTYPE
    USE_LOCALE_NUMERIC
    USE_LOCALE_TIME
    USE_PERLIO
    USE_PERL_ATOF
    USE_REENTRANT_API
    USE_THREAD_SAFE_LOCALE
  Built under linux
  Compiled at Dec 11 2026 12:04:52
  %ENV:
    PERLBREW_CONFIGURE_FLAGS="-de -Dcc=ccache\ gcc -Dld=gcc"
    PERLBREW_HOME="/home/demerphq/.perlbrew"
    PERLBREW_MANPATH="/home/demerphq/perl5/perlbrew/perls/perl-5.36.3/man"
    PERLBREW_PATH="/home/demerphq/perl5/perlbrew/bin:/home/demerphq/perl5/perlbrew/perls/perl-5.36.3/bin"
    PERLBREW_PERL="perl-5.36.3"
    PERLBREW_ROOT="/home/demerphq/perl5/perlbrew"
    PERLBREW_SHELLRC_VERSION="0.98"
    PERLBREW_VERSION="1.02"
    PERL_TEST_STATE_FILE="/home/demerphq/git_tree/perldev/test_state"
  @INC:
    lib
    /usr/local/lib/perl5/site_perl/5.45.6/x86_64-linux-thread-multi
    /usr/local/lib/perl5/site_perl/5.45.6
    /usr/local/lib/perl5/5.45.6/x86_64-linux-thread-multi
    /usr/local/lib/perl5/5.45.6
```

</details>
