Title: /\b(*COMMIT)/g finds an extra match at the end of a UTF-8 string

Module:

**Description**

Once `(*COMMIT)` is backtracked into, the match should fail without trying
any later start position. With a UTF-8 string, the start class search for
a boundary still tries the end of the string afterwards, and can match
there. The same string without the UTF-8 flag gives the right answer.

It affects `\b`, `\B`, their `/a` forms and `\b{lb}`. Byte strings are not
affected, because the byte scan has stepped past the end by the time it
tries the end of the string.

**Steps to Reproduce**

```
$ ./perl -e 'for my $upgrade (0, 1) {
        my $s = "a";
        utf8::upgrade($s) if $upgrade;
        my @pos;
        push @pos, $-[0] while $s =~ /\b(*COMMIT)/g;
        print $upgrade ? "UTF-8" : "bytes", ": @pos\n";
    }'
bytes: 0
UTF-8: 0 1
```

**Expected behavior**

Both lines should print `0`. The second `//g` iteration backtracks into
`(*COMMIT)` and should end the match there.

5.28.3 and earlier print `0` for both. 5.29.10 and every later release I
tried print `0 1` for the UTF-8 string. I have not bisected it, but
8c9c2723eb ([perl #134034], 5.29.10) looks likely. It made the UTF-8 scans
stop at the end of the string instead of stepping past it.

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
