# Sources for the hierarchy redesign

Every page was fetched on 2026-12-15 and the quoted text checked
against it, except where an entry says otherwise. Tags match the
citations in `design.md`.

## Python

- **P1** Built-in exceptions, hierarchy.
  https://docs.python.org/3/library/exceptions.html
  `BaseException` has five children: `BaseExceptionGroup`,
  `GeneratorExit`, `KeyboardInterrupt`, `SystemExit`, `Exception`.
  "The exception inherits from BaseException so as to not be
  accidentally caught by code that catches Exception and thus prevent
  the interpreter from exiting."
- **P2** Same page. `MemoryError` and `SystemError` are children of
  `Exception`. `RecursionError` derives from `RuntimeError`.
  `TimeoutError` and `FileNotFoundError` are under `OSError`.
  `ModuleNotFoundError` is under `ImportError`. `KeyError` and
  `IndexError` are under `LookupError`. `Warning` is under `Exception`.
- **P3** PEP 352, Required Superclass for Exceptions.
  https://peps.python.org/pep-0352/
  "If people have overly broad except clauses the expected behaviour
  does not occur."
- **P4** PEP 3151, Reworking the OS and IO exception hierarchy.
  https://peps.python.org/pep-3151/
  "The current variety of OS-related exceptions doesn't allow the user
  to filter easily for the desired kinds of failures." "Trying to map
  all errno mnemonics, indeed, seems foolish, pointless, and would
  pollute the root namespace." The new subclasses include
  `FileExistsError`, `FileNotFoundError`, `PermissionError`,
  `BlockingIOError`, `TimeoutError`, `ProcessLookupError`,
  `InterruptedError` and `ConnectionError`.
- **P5** asyncio exceptions.
  https://docs.python.org/3/library/asyncio-exceptions.html
  "Changed in version 3.8: CancelledError is now a subclass of
  BaseException rather than Exception."
- **P6** bpo-32528, "Change base class for futures.CancelledError".
  https://bugs.python.org/issue32528
  (mirror https://github.com/python/cpython/issues/76709)
  "asyncio.CancelledError unintentionally also suppressed in that code.
  So, sometimes coroutines are not cancellable." "Inheritance from
  Exception is very annoying, I saw issues with unexpected suppressing
  CancelledError many times."
- **P7** PEP 760, No More Bare Excepts. Status: Withdrawn.
  https://peps.python.org/pep-0760/
  "It can mask important errors that should be propagated."
- **P8** warnings.
  https://docs.python.org/3/library/warnings.html
  "A warning category must always be a subclass of the Warning class."
  "Since the Warning class is derived from the built-in Exception
  class, to turn a warning into an error we simply raise
  category(message)."
- **P9** Trio reference.
  https://trio.readthedocs.io/en/stable/reference-core.html
  "To remind you of this, it inherits from BaseException instead of
  Exception, just like KeyboardInterrupt and SystemExit do."

## Java

- **J1** `java.lang.Error`.
  https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/lang/Error.html
  "An Error is a subclass of Throwable that indicates serious problems
  that a reasonable application should not try to catch."
  Checked and unchecked classes, JLS 11.1.1:
  https://docs.oracle.com/javase/specs/jls/se21/html/jls-11.html
- **J2** `java.io.UncheckedIOException`, since 1.8.
  https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/io/UncheckedIOException.html
  "Wraps an IOException with an unchecked exception."
- **J3** Anders Hejlsberg, "The Trouble with Checked Exceptions".
  https://www.artima.com/articles/the-trouble-with-checked-exceptions
  "It is a breaking change for me to add D to the throws clause of that
  method".
- **J4** `java.lang.InterruptedException` extends `Exception`.
  https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/lang/InterruptedException.html

## .NET

- **N1** Using Standard Exception Types.
  https://learn.microsoft.com/en-us/dotnet/standard/design-guidelines/using-standard-exception-types
  "DO NOT throw or derive from ApplicationException."
- **N2** Krzysztof Cwalina, "ApplicationException considered useless",
  quoting Jeffrey Richter's annotation in the Framework Design
  Guidelines.
  https://learn.microsoft.com/en-us/archive/blogs/kcwalina/applicationexception-considered-useless
  "The original idea was that classes derived from SystemException
  would indicate exceptions thrown from the CLR (or system) itself,
  whereas non-CLR exceptions would be derived from
  ApplicationException. However, a lot of exception classes didn't
  follow this pattern. ... So, the ApplicationException class lost all
  meaning."
- **N3** `System.ApplicationException`.
  https://learn.microsoft.com/en-us/dotnet/api/system.applicationexception
  "You should derive custom exceptions from the Exception class rather
  than the ApplicationException class."
- **N4** `System.OperationCanceledException`, derived from `Exception`
  (through `SystemException` on older frameworks).
  https://learn.microsoft.com/en-us/dotnet/api/system.operationcanceledexception

## Ruby

- **Y1** `Exception`, built-in hierarchy: `NoMemoryError`,
  `ScriptError`, `SecurityError`, `SignalException`, `StandardError`,
  `SystemExit`, `SystemStackError`, `fatal`.
  https://docs.ruby-lang.org/en/master/Exception.html
- **Y2** `StandardError`.
  https://docs.ruby-lang.org/en/master/StandardError.html
  "A rescue clause without an explicit Exception class will rescue all
  StandardErrors (and only those)."
- **Y3** `ScriptError`.
  https://docs.ruby-lang.org/en/master/ScriptError.html
  "ScriptError is the superclass for errors raised when a script can
  not be executed because of a LoadError, NotImplementedError or a
  SyntaxError."
- **Y4** `Timeout::Error`, from the sources. No NEWS entry was found.
  1.8.7 has `class Error < Interrupt`:
  https://raw.githubusercontent.com/ruby/ruby/ruby_1_8_7/lib/timeout.rb
  1.9.1 has `class Error < RuntimeError`:
  https://raw.githubusercontent.com/ruby/ruby/ruby_1_9_1/lib/timeout.rb

## Raku

- **R1** `X::OS`. `role X::OS { has $.os-error }`.
  https://docs.raku.org/type/X/OS
  "Common role for all exceptions that are triggered by some error
  reported by the operating system".
- **R2** `X::IO`. `role X::IO does X::OS {}`.
  https://docs.raku.org/type/X/IO
- **R3** `X::Comp`. "Common role for compile-time errors."
  https://docs.raku.org/type/X/Comp
- **R4** `X::Control`.
  https://docs.raku.org/type/X/Control
  "This role turns an exception into a control exception". Such an
  exception "is caught by the CONTROL phaser instead of CATCH."
  Phasers: https://docs.raku.org/language/phasers
  `warn`: https://docs.raku.org/routine/warn
  "Throws a resumable warning exception, which is considered a control
  exception, and hence is invisible to most normal exception handlers."
- **R5** `X::AdHoc`.
  https://docs.raku.org/type/X/AdHoc
  "When die() is called on an argument which is not an Exception, the
  argument is wrapped in an exception of type X::AdHoc".

## Rust

- **U1** `std::io::ErrorKind`, `#[non_exhaustive]`.
  https://doc.rust-lang.org/std/io/enum.ErrorKind.html
  On `Other`: "Errors from the standard library that do not fall under
  any of the I/O error kinds cannot be matched on, and will only match
  a wildcard (_) pattern. New ErrorKinds might be added in the future
  for some of those."
- **U2** Announcing Rust 1.55.0.
  https://blog.rust-lang.org/2021/09/09/Rust-1.55.0.html
  "In previous versions of Rust, uncategorized errors used
  ErrorKind::Other; however, user-created std::io::Error values also
  commonly used ErrorKind::Other. In 1.55, uncategorized errors now use
  the internal variant ErrorKind::Uncategorized".
- **U3** The Rust Programming Language, chapter 9.
  https://doc.rust-lang.org/book/ch09-00-error-handling.html
  "Rust groups errors into two major categories: recoverable and
  unrecoverable errors."
- **U4** `std::error::Error`, with `source` and `downcast_ref`.
  https://doc.rust-lang.org/std/error/trait.Error.html

## Go

- **G1** Package `errors`.
  https://pkg.go.dev/errors
  "An error is considered to match a target if it is equal to that
  target or if it implements a method Is(error) bool such that
  Is(target) returns true."
- **G2** `net.Error`.
  https://pkg.go.dev/net#Error
  "Deprecated: Temporary errors are not well-defined. Most "temporary"
  errors are timeouts, and the few exceptions are surprising. Do not
  use this method."
  The proposal: https://github.com/golang/go/issues/45729
  "We currently do not have a good definition of "temporary"."
- **G3** Sentinel errors `ErrInvalid`, `ErrPermission`, `ErrExist`,
  `ErrNotExist`, `ErrClosed`.
  https://pkg.go.dev/io/fs#pkg-variables
  "Errors returned by file systems can be tested against these errors
  using errors.Is."
  `syscall.Errno`: https://pkg.go.dev/syscall#Errno
- **G4** `context.Canceled` and `context.DeadlineExceeded`.
  https://pkg.go.dev/context#pkg-variables
- **G5** "Working with Errors in Go 1.13".
  https://go.dev/blog/go1.13-errors
  "Do not wrap an error when doing so would expose implementation
  details."

## Swift

- **S1** SE-0304, Structured Concurrency.
  https://github.com/swiftlang/swift-evolution/blob/main/proposals/0304-structured-concurrency.md
  `struct CancellationError: Error`. "cancellation has no effect at all
  unless something checks for cancellation."

## Kotlin

- **K1** Cancellation.
  https://kotlinlang.org/docs/coroutines-cancellation.html
  "Catching CancellationException can break the cancellation
  propagation. If you must catch it, rethrow it to let the cancellation
  propagate correctly through the coroutine hierarchy."
  The class is an alias of `java.util.concurrent.CancellationException`:
  https://github.com/Kotlin/kotlinx.coroutines/blob/master/kotlinx-coroutines-core/jvm/src/Exceptions.kt

## POSIX

- **X1** `<errno.h>`.
  https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/errno.h.html
  "[EAGAIN] Resource unavailable, try again (may be the same value as
  [EWOULDBLOCK])."
- **X2** System Interfaces, 2.3 Error Numbers.
  https://pubs.opengroup.org/onlinepubs/9799919799/functions/V2_chap02.html
  "Implementations may support additional errors not included in this
  list, may generate errors included in this list under circumstances
  other than those described here".

## Common Lisp

- **C1** `serious-condition`.
  https://www.lispworks.com/documentation/HyperSpec/Body/e_seriou.htm
  "All conditions serious enough to require interactive intervention if
  not handled should inherit from the type serious-condition."
  `storage-condition`:
  https://www.lispworks.com/documentation/HyperSpec/Body/e_storag.htm
  "objects of type storage-condition are not of type error."
  `warning`:
  https://www.lispworks.com/documentation/HyperSpec/Body/e_warnin.htm
- **C2** Kent Pitman, "Condition Handling in the Lisp Language Family".
  https://www.nhplace.com/kent/Papers/Condition-Handling-2001.html
  "the use of IGNORE-ERRORS will succeed in trapping a file error but
  not a stack overflow."

## clang

- **D1** Internals Manual, the Diagnostics Subsystem.
  https://clang.llvm.org/docs/InternalsManual.html
  "The only diagnostics that cannot be mapped are NOTEs, which always
  follow the severity of the previously emitted diagnostic".
  Group definitions:
  https://raw.githubusercontent.com/llvm/llvm-project/main/clang/include/clang/Basic/Diagnostic.td
- **D2** Diagnostic flags reference. `-Wsign-compare` is controlled by
  both `-Wextra` and `-Wnon-gcc`.
  https://clang.llvm.org/docs/DiagnosticsReference.html
- **D3** User's Manual.
  https://clang.llvm.org/docs/UsersManual.html
  "-Werror=foo: Turn warning "foo" into an error."

## rustc

- **D4** Lint groups. `unused-extern-crates` is in both `unused` and
  `rust-2018-idioms`.
  https://doc.rust-lang.org/rustc/lints/groups.html
- **D5** Lint levels: allow, expect, warn, force-warn, deny, forbid.
  https://doc.rust-lang.org/rustc/lints/levels.html
- **D6** rustc dev guide, diagnostics. Levels error, warning, note and
  help.
  https://rustc-dev-guide.rust-lang.org/diagnostics.html
  "the lint must be registered for renaming or removal, which will
  trigger a warning if a user tries to use the old lint name."
- **D7** Error codes.
  https://doc.rust-lang.org/error_codes/E0001.html
  "this error code is no longer emitted by the compiler."
  https://rustc-dev-guide.rust-lang.org/diagnostics/error-codes.html

## Perl

- **L1** perldiag.
  https://perldoc.perl.org/perldiag
  "(W) A warning (optional). (D) A deprecation (enabled by default).
  (S) A severe warning (enabled by default). (F) A fatal error
  (trappable). (P) An internal error you should never see (trappable).
  (X) A very fatal error (nontrappable). (A) An alien error message
  (not generated by Perl)."
- **L2** warnings, Category Hierarchy.
  https://perldoc.perl.org/warnings
- **L3** warnings, Fatal Warnings. Same page.
  "the use of FATAL => 'all' is discouraged."
- **L4** `warnings::register`. Same page.
  "Creates a new warnings category with the same name as the package
  where the call to the pragma is used."
- **L5** UNIVERSAL.
  https://perldoc.perl.org/UNIVERSAL
  "by default DOES responds identically to isa."

## Others

- **M1** gRPC status codes.
  https://grpc.github.io/grpc/core/md_doc_statuscodes.html
  "Use UNAVAILABLE if the client can retry just the failing call."
- **E1** Erlang, Errors and Error Handling.
  https://www.erlang.org/doc/system/errors.html
  "Exceptions are run-time errors or generated errors and are of three
  different classes".

## Local sources

Read in `/home/demerphq/git_tree/perldev/xperl` at `72d1af6b01`:
`regen/diag_classes.pm`, `diag_conf.pl`, `universal.c`
(`sv_does_role_sv`), `lib/XPerl/Diagnostic.pm`,
`lib/XPerl/Diagnostic/Catalog.pm`, `Porting/diag-review/README.md`.
The proposal was read at
`topic/exception-proposal/planning/exception-model-proposal.md`.
