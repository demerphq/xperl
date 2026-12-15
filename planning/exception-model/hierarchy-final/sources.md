# References for the joint hierarchy design

The [design](design.md) uses the references below. The independent
[Fable](../hierarchy-fable/sources.md) and [Codex](../hierarchy-codex/sources.md)
bibliographies give more detail about the individual claims.

## XPerl

- [Proposal](../../exception-model-proposal.md)
- [Tree counts](../hierarchy-common/tree-summary.txt)
- [Catalog](../../../diag_conf.pl) and [class generator](../../../regen/diag_classes.pm)
- [Catalog flags](../../../regen/diag_lib.pm) and [regexp execution](../../../regexec.c)
- [Review table](../../../Porting/diag-review/diagnostic-error-family-proposal.tsv)
- [Locale delivery](../../../locale.c) and [locale macros](../../../perl.h)
- [Task](../../../lib/XPerl/Task.pm), [group](../../../lib/XPerl/Task/Group.pm)
  and [group tests](../../../t/op/async_group.t)
- [Async I/O](../../../lib/XPerl/Async/IO.pm)
- [Module registration](../../../lib/XPerl/Diagnostic/Catalog.pm)
- [Role checks](../../../universal.c)

## Python

- <https://docs.python.org/3/library/exceptions.html>
- <https://peps.python.org/pep-0352/>
- <https://peps.python.org/pep-3151/>
- <https://docs.python.org/3/library/asyncio-exceptions.html>
- <https://bugs.python.org/issue32528>
- <https://github.com/python/cpython/issues/76709>
- <https://peps.python.org/pep-0760/>
- <https://docs.python.org/3/library/warnings.html>
- <https://trio.readthedocs.io/en/stable/reference-core.html>

## Java

- <https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/lang/Error.html>
- <https://docs.oracle.com/javase/specs/jls/se21/html/jls-11.html>
- <https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/io/UncheckedIOException.html>
- <https://www.artima.com/articles/the-trouble-with-checked-exceptions>
- <https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/lang/InterruptedException.html>

## .NET

- <https://learn.microsoft.com/en-us/dotnet/standard/design-guidelines/using-standard-exception-types>
- <https://learn.microsoft.com/en-us/archive/blogs/kcwalina/applicationexception-considered-useless>
- <https://learn.microsoft.com/en-us/dotnet/api/system.applicationexception>
- <https://learn.microsoft.com/en-us/dotnet/api/system.operationcanceledexception>

## Ruby

- <https://docs.ruby-lang.org/en/master/Exception.html>
- <https://docs.ruby-lang.org/en/master/StandardError.html>
- <https://docs.ruby-lang.org/en/master/ScriptError.html>
- <https://raw.githubusercontent.com/ruby/ruby/ruby_1_8_7/lib/timeout.rb>
- <https://raw.githubusercontent.com/ruby/ruby/ruby_1_9_1/lib/timeout.rb>
- <https://docs.ruby-lang.org/en/master/syntax/exceptions_rdoc.html>

## Raku

- <https://docs.raku.org/type/X/OS>
- <https://docs.raku.org/type/X/IO>
- <https://docs.raku.org/type/X/Comp>
- <https://docs.raku.org/type/X/Control>
- <https://docs.raku.org/language/phasers>
- <https://docs.raku.org/routine/warn>
- <https://docs.raku.org/type/X/AdHoc>

## Rust

- <https://doc.rust-lang.org/std/io/enum.ErrorKind.html>
- <https://blog.rust-lang.org/2021/09/09/Rust-1.55.0.html>
- <https://doc.rust-lang.org/book/ch09-00-error-handling.html>
- <https://doc.rust-lang.org/std/error/trait.Error.html>
- <https://blog.rust-lang.org/2021/09/09/Rust-1.55.0/>

## Go

- <https://pkg.go.dev/errors>
- <https://pkg.go.dev/net#Error>
- <https://github.com/golang/go/issues/45729>
- <https://pkg.go.dev/io/fs#pkg-variables>
- <https://pkg.go.dev/syscall#Errno>
- <https://pkg.go.dev/context#pkg-variables>
- <https://go.dev/blog/go1.13-errors>
- <https://go.dev/ref/spec#Interface_types>

## Swift

- <https://github.com/swiftlang/swift-evolution/blob/main/proposals/0304-structured-concurrency.md>
- <https://github.com/swiftlang/swift/blob/main/docs/ErrorHandlingRationale.md>
- <https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/Protocols.md>
- <https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/ErrorHandling.md>

## POSIX

- <https://pubs.opengroup.org/onlinepubs/9799919799/basedefs/errno.h.html>
- <https://pubs.opengroup.org/onlinepubs/9799919799/functions/V2_chap02.html>
- <https://pubs.opengroup.org/onlinepubs/9699919799/basedefs/errno.h.html>

## Common Lisp

- <https://www.lispworks.com/documentation/HyperSpec/Body/e_seriou.htm>
- <https://www.lispworks.com/documentation/HyperSpec/Body/e_storag.htm>
- <https://www.lispworks.com/documentation/HyperSpec/Body/e_warnin.htm>
- <https://www.nhplace.com/kent/Papers/Condition-Handling-2001.html>

## clang

- <https://clang.llvm.org/docs/InternalsManual.html>
- <https://raw.githubusercontent.com/llvm/llvm-project/main/clang/include/clang/Basic/Diagnostic.td>
- <https://clang.llvm.org/docs/DiagnosticsReference.html>
- <https://clang.llvm.org/docs/UsersManual.html>
- <https://github.com/llvm/llvm-project/blob/main/clang/include/clang/Basic/DiagnosticGroups.td>

## rustc

- <https://doc.rust-lang.org/rustc/lints/groups.html>
- <https://doc.rust-lang.org/rustc/lints/levels.html>
- <https://rustc-dev-guide.rust-lang.org/diagnostics.html>
- <https://doc.rust-lang.org/error_codes/E0001.html>
- <https://rustc-dev-guide.rust-lang.org/diagnostics/error-codes.html>

## Perl

- <https://perldoc.perl.org/perldiag>
- <https://perldoc.perl.org/warnings>
- <https://perldoc.perl.org/UNIVERSAL>

## gRPC

- <https://grpc.github.io/grpc/core/md_doc_statuscodes.html>
- <https://github.com/grpc/grpc/blob/master/doc/statuscodes.md>

## Design essays

- <https://ericlippert.com/2008/09/10/vexing-exceptions/>
- <https://joeduffyblog.com/2016/02/07/the-error-model/>
- <https://learn.microsoft.com/en-us/archive/blogs/kcwalina/how-to-design-exception-hierarchies>
