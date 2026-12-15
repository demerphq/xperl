# Sources

These are the primary references used in the comparison and design.
The POSIX link is a republication of the standard's reference text.

## Python

- Built-in exceptions and the class tree — https://docs.python.org/3/library/exceptions.html
- Antoine Pitrou, PEP 3151, including the compatibility strategy and errno dispatch — https://peps.python.org/pep-3151/
- asyncio exception types and the 3.8 cancellation change — https://docs.python.org/3/library/asyncio-exceptions.html
- CPython's discussion and decision to change cancellation inheritance — https://github.com/python/cpython/issues/76709
- asyncio timeout boundary and task cancellation — https://docs.python.org/3/library/asyncio-task.html#asyncio.timeout

## Java, .NET and Ruby

- Java Language Specification, kinds and compile-time checking of exceptions — https://docs.oracle.com/javase/specs/jls/se25/html/jls-11.html
- Microsoft Framework Design Guidelines, including ApplicationException — https://learn.microsoft.com/en-us/dotnet/standard/design-guidelines/using-standard-exception-types
- System.ApplicationException API guidance for custom exceptions — https://learn.microsoft.com/en-us/dotnet/api/system.applicationexception
- Ruby exception handling and default rescue — https://docs.ruby-lang.org/en/master/syntax/exceptions_rdoc.html
- Ruby built-in exception tree — https://docs.ruby-lang.org/en/master/Exception.html

## Raku, Rust, Go and Swift

- Raku documented types, including X:: classes and exception roles — https://docs.raku.org/types.html
- Raku X::Comp — https://docs.raku.org/type/X/Comp
- Raku X::OS — https://docs.raku.org/type/X/OS
- Rust std::io::ErrorKind — https://doc.rust-lang.org/std/io/enum.ErrorKind.html
- The Rust Book, shared behavior with traits — https://doc.rust-lang.org/book/ch10-02-traits.html
- Go standard library, errors.Is and errors.As — https://pkg.go.dev/errors
- Go team's rationale for Go 1.13 error wrapping and matching — https://go.dev/blog/go1.13-errors
- Go specification, interface types — https://go.dev/ref/spec#Interface_types
- Go net.Error and the deprecation of Temporary — https://pkg.go.dev/net#Error
- The Swift Programming Language, protocols — https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/Protocols.md
- The Swift Programming Language, Error and error handling — https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/ErrorHandling.md

## POSIX, Common Lisp and diagnostic policy

- POSIX.1-2017 Programmer's Manual, errno.h — https://man7.org/linux/man-pages/man0/errno.h.0p.html
- Common Lisp HyperSpec, serious-condition — https://www.lispworks.com/documentation/HyperSpec/Body/e_seriou.htm
- Common Lisp HyperSpec, error signaling — https://www.lispworks.com/documentation/HyperSpec/Body/f_error.htm
- Clang diagnostic group membership — https://clang.llvm.org/docs/DiagnosticsReference.html
- Clang warning and error controls — https://clang.llvm.org/docs/UsersManual.html#options-to-control-error-and-warning-messages
- rustc lint groups — https://doc.rust-lang.org/rustc/lints/groups.html
- rustc lint levels — https://doc.rust-lang.org/rustc/lints/levels.html
- Perl warnings pragma, category hierarchy and fatalization — https://perldoc.perl.org/warnings

## XPerl inputs

- Exception proposal and decisions E8, E9, E15, E17 and E20 — [Proposal](../../exception-model-proposal.md)
- Catalog and class generation — [diag_conf.pl](../../../diag_conf.pl) · [regen/diag_classes.pm](../../../regen/diag_classes.pm) · [regen/diag.pl](../../../regen/diag.pl) · [regen/diag_mapping.pl](../../../regen/diag_mapping.pl)
- [Diagnostic subtree snapshot](tree-dump.txt) and [class mapping](mapping.txt)
- Runtime organization and delivery — [pod/perlexcept.pod](../../../pod/perlexcept.pod) · [pod/perlexceptguts.pod](../../../pod/perlexceptguts.pod) · [lib/XPerl/Diagnostic.pm](../../../lib/XPerl/Diagnostic.pm) · [lib/XPerl/Diagnostic/Catalog.pm](../../../lib/XPerl/Diagnostic/Catalog.pm)
- Construction, role algebra and nominal query — [pp_ctl.c](../../../pp_ctl.c) · [class.h](../../../class.h) · [class.c](../../../class.c) · [universal.c](../../../universal.c) · [pod/perlclass.pod](../../../pod/perlclass.pod)
- Task cancellation, deadlines and group shutdown — [lib/XPerl/Task.pm](../../../lib/XPerl/Task.pm) · [lib/XPerl/Task/Group.pm](../../../lib/XPerl/Task/Group.pm)
- Producer review workflow — [Porting/diag-review/classification-review.md](../../../Porting/diag-review/classification-review.md)
