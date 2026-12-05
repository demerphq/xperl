# PostgreSQL and MySQL async integration

Investigation on 2026-12-01, after completing the initial async feature
checklist. This is a design assessment with a manual driver probe, not an
implemented database service. SQLite is outside the requested scope.

## Direction

Use separate, connection-owning Perl worker processes for a general DBI
adapter. This keeps blocking driver calls outside the scheduler and retains
DBI's existing parameter binding, conversions and driver behavior. Bound
the request queue and result batches. Pin each transaction to one connection.

Bounded IPC does not bound the driver's own result buffer. A streaming
contract needs driver-specific fetching or server cursors, and separate
limits for worker memory. PostgreSQL cursors introduce transaction lifetime
requirements; MySQL streaming holds the connection until rows are drained.

Investigate a PostgreSQL native path separately. DBD::Pg provides useful
connection and query state machines, but those interfaces do not establish
that every driver operation is nonblocking. MySQL's current DBD async query
API demonstrably blocks during result collection. Do not describe a wrapper
around either driver's readiness check as fully asynchronous DBI.

These are proposed implementation choices. No worker pool, connection pool
or database task API has been added to XPerl.

## Source baseline

The upstream Git snapshots below were downloaded and inspected. Their
versions identify their source trees, not a claim that those trees are
published releases.

| Source | Snapshot |
| --- | --- |
| [DBD::Pg](https://github.com/bucardo/dbdpg/tree/f1bd5602c7ae2c4a813b2fd77992d03995cb2e52) | `f1bd5602c7ae2c4a813b2fd77992d03995cb2e52`, 3.22.0 unreleased |
| [DBD::mysql](https://github.com/perl5-dbi/DBD-mysql/tree/a1ebf7036460bb45186d0144d45fd0a3ba303b43) | `a1ebf7036460bb45186d0144d45fd0a3ba303b43`, 5.014 |
| [Mojo::Pg](https://github.com/mojolicious/mojo-pg/tree/1460e32e1508a189b729b50868766335560fd1b2) | `1460e32e1508a189b729b50868766335560fd1b2` |
| [Mojo::mysql](https://github.com/jhthorsen/mojo-mysql/tree/98c9f078783b63623f3faedf0565b5c9c937bfb1) | `98c9f078783b63623f3faedf0565b5c9c937bfb1` |
| [DBD::PgAsync](https://github.com/rweikusat/dbdpg/tree/4ad4df66dee5fdda731f3746a0e1fec8e9eecb91) | `4ad4df66dee5fdda731f3746a0e1fec8e9eecb91` |
| [DBIx::Loop](https://metacpan.org/release/LNATION/DBIx-Loop-0.09) | CPAN 0.09; inspected `include/dbil_native.h` and its module reference |

## Prior art

Mojo::Pg and Mojo::mysql demonstrate the small driver-specific adapter:
start an async query, register socket interest, check readiness and collect
the outcome. Mojo::mysql queues queries on a connection. Mojo::Pg retains
statements that cannot safely be finished while a query is active.
[Mojo::Pg's reference](https://docs.mojolicious.org/Mojo/Pg) explicitly
distinguishes asynchronous query waiting from its blocking I/O operations.
Its pool also illustrates why concurrent queries require distinct connections.

[AnyEvent::DBI](https://metacpan.org/pod/AnyEvent::DBI) runs DBI in a separate
server process, with serialized requests and responses. Its connection lives
in that process; callbacks remain in the parent. This is relevant prior art
for isolating an arbitrary blocking DBD without moving a live DBI handle.

[DBIx::Async](https://metacpan.org/pod/DBIx::Async) is the IO::Async-related
DBI worker implementation. Its reference warns about the cost of forwarding
fine-grained DBI operations. Prefer a query plus bounded batches over one
IPC exchange for every fetched row.

DBIx::Loop combines a worker backend with an optional DBD::Pg socket backend,
and supplies adapters for existing loops. Its transaction interface reserves
a worker connection until commit or rollback. The inspected native backend
supports Pg, not MySQL, and calls `pg_result` after `pg_ready`. It is useful
prior art, rather than evidence that all driver phases avoid blocking.

DBD::PgAsync extends asynchronous operation to transaction control, ping,
savepoints and prepared-statement disposal through `pg_use_async`. Inspect
this design before proposing equivalent DBD::Pg changes. Sending a request
without waiting for its reply still needs a separate audit of write
backpressure and cancellation; this investigation has not built PgAsync.

[Coro::Mysql](https://metacpan.org/pod/Coro::Mysql) takes another approach:
it replaces connection I/O handlers so calls can suspend the current Coro
thread. That depends on driver/client-library integration and Coro's execution
model. It is not a Perl wrapper that XPerl can adopt unchanged.

## Driver operations

| Phase | DBD::Pg snapshot | DBD::mysql snapshot |
| --- | --- | --- |
| Connect | `pg_async_connect` and `pg_continue_connect` wrap `PQconnectStart`/`PQconnectPoll`; the socket may change between calls | `mysql_real_connect`, blocking |
| Submit | `pg_async` uses `PQsendQuery*`; async server preparation is supported; general write-backpressure handling needs further work | `async => 1` uses `mysql_send_query`; async preparation disables server-side prepared execution, or rejects incompatible strict settings |
| Wait | `pg_ready` calls `PQconsumeInput` and `PQisBusy` | `mysql_async_ready` checks socket readiness |
| Collect | `pg_result` loops over `PQgetResult`; ordinary results are buffered; do not extend the simple-query probe to COPY, multiple results or streaming guarantees | `mysql_async_result` calls blocking `mysql_read_query_result` and `mysql_store_result` |
| Transaction/control operations | Ordinary commit, rollback, ping and some statement disposal paths use synchronous libpq calls | Ordinary DBI transaction/control methods are synchronous |
| Cancel | `pg_send_cancel` calls blocking `PQcancel`; `pg_cancel` also collects the query outcome | Use a separate control connection for `KILL QUERY`; then collect the interrupted query's outcome |

The relevant implementation files are the pinned drivers' `dbdimp.c` and
their XS entry points. DBD::Pg's change history records asynchronous connect
and asynchronous preparation in 3.19.0. Test older releases separately.

[libpq 16](https://www.postgresql.org/docs/16/libpq-async.html) has the lower
level facilities for nonblocking query submission, output flushing, input
consumption and result collection. A complete adapter must handle both read
and write readiness and drain results until the connection is reusable.
[Connection polling](https://www.postgresql.org/docs/16/libpq-connect.html)
can still perform blocking hostname lookup; `hostaddr` avoids that lookup
while `host` can retain the authentication/TLS name.

[libpq 17 cancellation](https://www.postgresql.org/docs/17/libpq-cancel.html)
adds a nonblocking cancellation state machine. The installed libpq 16.15
does not provide it. Check client-library capabilities independently of the
server version.

[Oracle's MySQL C API](https://dev.mysql.com/doc/c-api/8.0/en/c-api-asynchronous-interface.html)
has nonblocking connect, query, result collection, fetching and disposal
functions. The installed 8.0.46 headers expose these interfaces, but the
inspected DBD path does not use them. A native adapter needs additional XS
or upstream driver work. Its calling conventions, authentication and transport
restrictions, buffer lifetimes and unsupported operations must be part of
that design; see the [usage contract](https://dev.mysql.com/doc/c-api/8.0/en/c-api-asynchronous-interface-usage.html).

MariaDB Connector/C is a possible client-library alternative for the MySQL
server, not a change of server scope. Its
[`_start`/`_cont` interface](https://mariadb.com/docs/server/reference/product-development/mariadb-internals/using-mariadb-with-your-programs-api/non-blocking-client-library/non-blocking-api-reference)
reports the events needed to continue. Compatibility with the chosen MySQL
authentication and server features needs its own tests. The DBD::MariaDB
async API must be audited separately from that underlying C API.

## Local evidence

On Linux Mint 22.3, both upstream driver trees built against the ordinary
installed XPerl checkpoint `d70a13c358`, with DBI 1.656. The probe ran with
the source-tree interpreter at `3b6e02fa37`. Servers and development libraries
are PostgreSQL/libpq 16.15 and MySQL/libmysqlclient 8.0.46.

`Porting/async-database-probe.pl` passes its connection, delayed-query,
concurrent-timer, rollback, cancellation, SQLSTATE and connection-reuse
checks against the dedicated local databases. PostgreSQL cancellation is
followed by rollback of the interrupted transaction. MySQL cancellation uses
another connection belonging to the same test account. The interrupted MySQL
query is an ordinary aggregate: interrupting `SLEEP` can instead return a
successful result containing its interruption indicator.

The MySQL query returns buffered row data gradually. After the readiness
method reports success, its result call occupies about 0.36 seconds waiting
for the remaining rows. This is a blocking-behavior reproducer, not a
throughput benchmark. PostgreSQL's corresponding small probe did not show
that delay; it does not establish a general nonblocking guarantee.

The probe intentionally uses private task readiness registration on a
duplicated driver descriptor. `XPerl::Async::IO` byte operations change the socket's
nonblocking flags, including aliases, so they are not an appropriate generic
watcher for an independently managed database client. No public external
descriptor-watching contract is established by this probe.

Load the installed or isolated drivers using `PERL5LIB` or `-I`, export
`XPERL_PG_PASSWORD` and `XPERL_MYSQL_PASSWORD`, then run:

```sh
./perl -Ilib Porting/async-database-probe.pl
```

The probe expects `xperl_async` databases and logins on `127.0.0.1`. It uses
temporary tables, rolls back its test insert and interrupts its own query.
Keep credentials outside the repository.

## DBI PR 185

Assessed 2026-12-05. [DBI PR #185](https://github.com/perl5-dbi/dbi/pull/185)
is CJ Collier's draft of nonblocking execution in DBI itself. It is open
and unmerged, with companion PRs for DBD::Pg, DBD::mysql, DBD::MariaDB,
DBD::ODBC and several Google Cloud drivers.

The draft adds a driver-facing interface, not an end-user one. A handle
connected with `Async => $event_loop` reports would-block through
`AsyncWantRead` and `AsyncWantWrite` rather than an error. Drivers expose
internal readiness methods, which DBI wraps in a callback. A backend
subclass of `DBI::EventLoop` implements `watch_fd($fd, $mode, $cb)` and
`unwatch_fd($fd)`, with optional polling hooks for drivers that have no
descriptor (ODBC) and `on_wait` and `on_busy` hooks for stackful
coroutines. `connect` and server-side `prepare` still block, and one
connection carries one operation at a time.

Leon Timmermans's review on 2026-12-04 judged the application-level
example unusable, asked for async `connect` and `prepare`, and suggested
designing the user interface first, possibly as a separate `DBI::Async`
that loop-specific modules wrap. The author agreed and proposed exactly
that layering: the PR as a thin driver interface, with pooled
`Future::IO`, Mojo, IO::Async and AnyEvent front ends above it. The
interface is therefore likely to change.

For XPerl the layering fits. A `DBI::EventLoop` backend maps `watch_fd` to
the scheduler's readiness watch, and an XPerl front end can give the
one-line form the review asked for, `await $db->selectall_arrayref(...)`,
with a pool of connections for concurrent queries. The `on_wait` hook does
not apply: DBI calls it from inside XS, and an XPerl task cannot suspend
through a native call. XPerl would use the explicit nonblocking mode only.

Until upstream settles, this changes the plan as follows:

- The worker-process baseline remains the fallback for drivers without
  the new interface, and for blocking `connect`, `prepare` and DNS.
- Check each companion driver PR against the evidence below before
  calling it nonblocking. MySQL result collection blocked in the
  measured release.
- Do not bundle or port the draft. Revisit when PR #185 or its successor
  merges, and prototype the XPerl backend against DBD::Pg first, since
  libpq already provides a nonblocking connect and result state machine.

## Implementation boundaries and next work

- [ ] Prototype a persistent Perl worker connection for each server. The
  current native disk/DNS workers execute C, not arbitrary Perl DBI methods.
  Subprocess capture does not provide a persistent interactive DBI transport.
- [ ] Specify bounded request admission and row/byte batches, worker failure,
  connection retirement and cancellation acknowledgement. A failed worker
  must not silently replay a write or continue a transaction elsewhere.
- [ ] Reserve a connection through an entire transaction. An observer timeout
  ceases waiting; it does not make the busy connection available to a pool.
  Query cancellation must collect/drain and restore transaction state, or
  discard the connection. Cancellation cannot promise to undo committed work.
- [ ] Preserve SQLSTATE, driver error codes and operation context in canonical
  XPerl exceptions. Keep credentials and SQL parameter values out of errors.
- [ ] Add slow-result, large-parameter, disconnect, pool saturation, abandoned
  transaction and root-exit tests before exposing a public database API.
- [ ] Compare the worker baseline with a restricted PostgreSQL native adapter.
  Qualify connect, submit, prepare, fetch, transaction control, cleanup and
  cancellation separately, including TLS and hostname resolution.

Driver changes belong in their upstream repositories. Any XPerl compatibility
patches need the corresponding exact-release ports-registry records before
an import. No bundled CPAN driver was changed during this investigation.
