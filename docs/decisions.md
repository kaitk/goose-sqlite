# Decisions

The record of goose-sqlite's design decisions, for contributors and agents: each dated,
with its reason and the trade-off that matters. How the package works, for its users, is
[architecture](architecture.md).

## Settled

- **Bindings, not SQLite in Goose.** SQLite is about 250,000 lines of C, and its file
  format and query planner are not what measuring Goose is about (2026-10-19).
- **SQLite before Postgres.** It needs no network code, so it waits on nothing in
  goose-http, and goose-rest needs a database for its examples and best practices
  (goose-rest's task 035). snowtime-native, which a Goose port would replace, already
  runs on SQLite (2026-10-19).
- **A `Conn` that keeps statements by their SQL.** A query is its SQL and its values,
  `query(c, sql, a, b) { r => ... }`, as goose-postgres's facade and snowtime-native's
  `prepare_cached` write it, with no handle for the program to keep or finalize. The
  lookup compares the SQL's bytes with each kept statement's, a few hundred bytes at
  most, against a query's microseconds. Composable SQL, such as snowtime-native's
  fragments, waits for a program that builds its SQL (2026-11-12).
- **`Conn` is a handle whose statement cache lives with the connection in the shim.**
  Keeping the cache inline on `Conn` made copying a `Conn` create a second, separate
  cache; passing a `Conn` to an untyped parameter (`fn count(c)`), which binds a
  fixed-size argument by value, silently leaked its prepared statements and left
  `close(c)` returning `false`. Three placements were weighed:
  - A table in Goose: Goose globals are per-thread, so handing a `Conn` across threads
    or sharing a serialized connection across threads would split the cache across
    thread-local tables and leave statements unfinalized at `close`.
  - Merging `Conn` into `Db`: breaks `Conn { db: open(path), .. }` callers and collides
    with `exec(db, sql)`, which runs multi-statement SQL through `sqlite3_exec` and
    returns nothing, whereas `exec(c, sql)` runs one prepared statement and returns
    `changes`.
  - Attaching the cache to the `Db`'s slot in `shim/sqlite.c`: `Conn` shrinks to
    `struct Conn { db: Db }`, a flat handle whose copies share the same connection and
    cache across untyped parameters, struct fields, and `thread_spawn`, while
    `Conn { db: open(path), .. }` keeps working. The slot reuses its `db` field in a
    union and allocates the cache lazily on first `Conn` use, so `Stmt` slots and
    connections that never use `Conn` pay no memory, and `close` frees the cache when
    SQLite closes the connection. Access is guarded by `sqlite3_db_mutex` (a no-op when
    opened with `NO_MUTEX`), and a per-slot `in_use` flag replaces `sqlite3_stmt_busy`
    so neither nested queries nor concurrent threads share an active statement.

  The trade-off: the cache lookup and bookkeeping move from Goose into `shim/sqlite.c`
  (as the handle table and `sq_savepoint` already do, for the same cross-thread
  reason), and inspecting the count becomes `statements(c)` instead of a `c.statements`
  field (2026-12-21).
- **`query` and `exec` check parameter counts, take up to ten arguments, and bind `IN`
  lists through `placeholders` and `list`.** Before binding, `query` compares the total
  number of values given with `parameter_count(s)` and fails with `MISUSE` when they
  differ, so a call that leaves a parameter out never runs with it as NULL. Overloads
  run from 0 to 10 arguments: Goose has no variadic user functions or tuple types, and
  default parameters require a concrete type, so positional overloads are the lightest
  way to cover ordinary inserts without a struct per query. For an `IN (...)` list from
  a slice, `placeholders(n)` writes `"?, ?, ?"` and `list(values)` wraps a `const T[:]`
  in `List<T>` so `query` and `exec` can bind each element in order without colliding
  with `const u8[:]` text values (a generic `const T[:]` overload would tie with
  `const u8[:]` on `u8[>..]` and `u8[]` arguments under Goose's overload rules). For an
  empty slice, `placeholders(0)` returns `""` and `list` binds nothing, so SQLite
  evaluates `IN ()` as false and `NOT IN ()` as true without a caller special case
  (2026-12-21).
- **Blob parameters in `query` and `exec` are wrapped with `bytes(data)`.** Plain
  `const u8[:]` arguments bind as SQLite `TEXT`, and SQLite never compares a `TEXT`
  value equal to a `BLOB` column. Wrapping a byte slice (including fixed arrays such as
  `u8[32]`) in `Bytes` through `bytes(data)` binds it through `bind_blob`, counts as one
  parameter, and works inside `list(values)` for `IN (...)` lists of blobs. The helper
  is named `bytes` rather than `blob` so it doesn't share an overload set with the
  column reader `blob(r, i, out)` or get confused with it at a call site; `Bytes` is a
  concrete struct type, so `param_count`, `bind`, and `bind_arg` resolve by exact match
  with no ambiguity against `const u8[:]` or `List<T>` (2026-12-21).
- **Synchronous, one connection per thread.** SQLite's calls block. Plod runs a query
  on embedded SQLite in the route, on the worker, as CPU work, since the page cache
  answers it without a wait; a lane helps only work long enough to hold up the
  worker's other connections (Plod's architecture, "Waiting on a lane"; this replaces
  "on a lane, never on a worker", 2026-11-12). Each thread owns its connection, as in
  snowtime-native: one writer thread, and read-only WAL connections each owned by one
  reader thread (`crates/server/src/connections.rs`) (2026-10-19).
- **The amalgamation in the repository, built from the `.build` sidecar.** Every
  platform then builds the same SQLite version with the same compile-time options, with
  no system library: macOS's is old, Windows has none, and Linux needs a `-dev` package.
  rusqlite's `bundled` feature, which snowtime-native uses, does the same.
  `vendor/sqlite/` holds `sqlite3.c` and `sqlite3.h` from SQLite's amalgamation zip,
  unchanged; [development](development.md#sqlite) names the version and its checksum.
  The cost is one 9.6 MB C file, which `goose build` compiles once per C compiler and
  keeps under `GOOSE_HOME`: 10 to 15 s at `-O2` on a loaded M1 Pro with clang, and 22
  to 25 s on the same machine's Linux arm64 VM with gcc
  ([results](results.md#build-times)). Later builds take under half a second
  (2026-10-19).
- **SQLite 3.54.1, the latest release.** The pin moves to each new release, in its own
  commit, with the tests ([development](development.md#move-the-sqlite-pin))
  (2026-10-19).
- **SQLite's recommended compile-time options, with two departures and two
  additions.** `sqlite.build` passes them to `sqlite3.c` and the shim. From SQLite's
  [recommended set](https://sqlite.org/compile.html#rcmd), which SQLite tests as one
  configuration: `SQLITE_DQS=0`, `SQLITE_DEFAULT_MEMSTATUS=0`,
  `SQLITE_DEFAULT_WAL_SYNCHRONOUS=1`, `SQLITE_LIKE_DOESNT_MATCH_BLOBS`,
  `SQLITE_OMIT_DECLTYPE`, `SQLITE_OMIT_DEPRECATED`, `SQLITE_OMIT_PROGRESS_CALLBACK`,
  `SQLITE_OMIT_SHARED_CACHE`, `SQLITE_OMIT_AUTOINIT`, and `SQLITE_STRICT_SUBTYPE=1`.
  Together SQLite measures them as about 5 percent fewer CPU cycles. The shim calls
  `sqlite3_initialize` before each open, as `SQLITE_OMIT_AUTOINIT` requires. The
  departures (2026-10-19):
  - `SQLITE_THREADSAFE=2`, not 0: a program opens connections on several threads, which
    0 forbids. 2 compiles SQLite's mutexes in and leaves each connection's off by
    default; the shim's open turns it on for every connection (next decision).
  - `SQLITE_MAX_EXPR_DEPTH` keeps its default of 1000, not 0: the depth check turns an
    expression nested too deep into an error rather than a stack overflow, and a
    Goose worker thread runs on the platform's default native stack, 512 KB on macOS
    and 1 MB on Windows.

  The additions: `SQLITE_OMIT_LOAD_EXTENSION`, since a program loads no SQLite
  extension at run time and so needs no `dlopen`; and `SQLITE_MAX_WORKER_THREADS=0`,
  since the package starts no threads, and SQLite's sorter would otherwise be allowed
  to. `SQLITE_DEFAULT_FOREIGN_KEYS=1` is a later decision's.
- **Every connection is serialized: its mutex is on.** The shim opens each connection
  with `SQLITE_OPEN_FULLMUTEX`, so it takes its mutex on each call, and two threads
  that use one `Db` or its statements at once wait for each other rather than corrupt
  SQLite's memory. A `Db` is a flat handle that crosses `thread_spawn` and queues, so
  nothing stops a program from using it on two threads, and the compiler can't check
  the one-thread rule. `SQLITE_THREADSAFE=2` stays: SQLite's `openDatabase` takes
  `SQLITE_OPEN_FULLMUTEX` whenever the mutexes are compiled in, which 2 does, so the flag
  alone gives each connection what `SQLITE_THREADSAFE=1` would make the default. One
  connection per thread stays the recommended layout: the mutex makes sharing safe, not
  fast, since the threads then take turns. The cost is an uncontended mutex per call:
  about 10 ns a call on an M1 Pro under macOS and 5 ns under Linux in Docker, against
  about 7 ns for a call without it ([results](results.md#connection-mutex)), and nothing
  next to a query that reads a page. This replaces the multi-thread mode of
  `SQLITE_THREADSAFE=2`'s entry of 2026-10-19, where a connection had no mutex and two
  threads using it at once corrupted it (2026-10-19). A program that keeps a
  connection on one thread opens it with `NO_MUTEX` and skips the lock: a query that
  reads 20 rows of 5 columns makes about 300 calls, and the mutex was 6 percent of a
  feed server's instructions under callgrind (Plod's task 063). The default stays
  serialized, so sharing a connection by mistake stays sound (2026-11-12).
- **`busy_timeout` is SQLite's, and the yielding handler is a call of its own.**
  `busy_timeout` calls `sqlite3_busy_timeout`, which waits by time and which
  `PRAGMA busy_timeout` reads and sets, as every SQLite tool expects.
  `busy_timeout_yielding` keeps the shim's handler, which yields the CPU for its first
  64 tries, then sleeps a millisecond a try, until the timeout has passed since its
  first try. It is for a thread that serves requests from an event loop, which answers
  nothing while SQLite's handler sleeps 1, 2, 5, and 10 ms: event-loop writers in two
  processes on one CPU held 16,700 requests a second with it, against 9,600 with
  SQLite's handler (Plod's task 063). In closed loops, one request at a time, SQLite's
  handler held 24% more requests and a lower p99, since a sleeping process leaves the
  CPU to the other ([results](results.md#busy-handlers)). The cost of the yielding one:
  `PRAGMA busy_timeout` reads 0 while it is set, and setting the pragma replaces it.
  This replaces the entry of 2026-11-12, "`busy_timeout` yields before it sleeps",
  whose handler counted tries rather than time, so its timeout ran past `ms` by its
  yields and by each sleep's overshoot, and which a `PRAGMA busy_timeout` replaced
  without a sign (2026-12-20).
- **Foreign keys are enforced by default, and a connection can turn them off.**
  `sqlite.build` passes `SQLITE_DEFAULT_FOREIGN_KEYS=1`, as rusqlite's `bundled` build,
  which snowtime-native uses, does, so a schema's `REFERENCES` hold without a pragma
  on each connection. `sqlite::open(path, flags, false)` turns them off for that
  connection, with `PRAGMA foreign_keys = OFF`, for a bulk load or a migration that
  rebuilds a table. SQLite's own default is off, so SQL written for other SQLite
  builds may fail here where it passed there (2026-10-19). This replaces the open
  question of 2026-10-19.
- **Every connection is defensive and distrusts the schema.** The shim's open sets
  `SQLITE_DBCONFIG_DEFENSIVE` on and `SQLITE_DBCONFIG_TRUSTED_SCHEMA` off, as
  [SQLite's security advice](https://sqlite.org/security.html) recommends for a
  database file that may come from elsewhere: SQL can't corrupt the file on purpose
  (`PRAGMA writable_schema = ON` and `schema_version = N` are ignored, and
  `sqlite_schema` can't be written), and the schema's views and triggers can't call
  functions with side effects. Both are set with `sqlite3_db_config` at open rather
  than `SQLITE_TRUSTED_SCHEMA=0` in `sqlite.build`: defensive mode has no compile-time
  option, so open sets it anyway, and the two then sit together in one place. A program
  can turn `trusted_schema` back on with its pragma; defensive mode has no pragma
  (2026-10-19).
- **No optional SQLite extensions yet.** FTS5, R*Tree, the math functions, and the
  session extension stay out until a program needs one; the JSON functions are built
  in. Each adds compile time and code to every program that imports the package
  (2026-10-19).
- **The package's own catcher, `sqlite::run`, rather than the stdlib's `exception`.**
  A call that fails leaves through `return ... from run`, carrying a `sqlite::Error`
  of SQLite's extended result code and message. The compiler then checks that each
  call that can fail runs inside a `run` or a `transaction`. With `exception::throw`, a
  sqlite error inside a program's own `exception::try<u8[]>` would be a type error, so
  the package's errors stay apart from the program's. The trade-off: a program that
  wants one handler for both wraps one in the other (2026-10-19).
- **Handles are flat, and name a slot in the shim's table.** `Db` and `Stmt` each hold
  an `i64`, so they cross `thread_spawn` and queues, and C keeps no pointer into Goose
  memory: SQLite copies bound text and blobs (`SQLITE_TRANSIENT`), and column values
  are appended to the caller's `u8[>..]`. The `i64` is a slot index and that slot's
  generation, not SQLite's address: `close` and `finalize` free the slot and bump the
  generation, and every call looks its handle up first. Goose copies a struct freely,
  so a copy of a `Stmt` finalized through another, or of a `Db` closed through
  another, used to reach freed memory; now it is stale, and a call that can fail
  fails with `MISUSE`, while the rest read as nothing or do nothing. One table serves
  every thread, rather than a table per thread, since a handle crosses threads when a
  program hands a connection over. Opening, closing, preparing, and finalizing change
  the table under SQLite's static application mutex (`SQLITE_MUTEX_STATIC_APP1`). A
  lookup takes no lock: the slots sit in chunks of 1,024 that never move once
  allocated, up to 16,384 chunks, and a handle reaches another thread only through a
  queue, after the call that made it. The mutex on each lookup, about 8 ns
  ([results](results.md#handle-lookups)), was 6 percent of a feed server's
  instructions, one per column read (Plod's task 063, 2026-11-12). The table guards
  the slots, not a call in progress: closing a connection on one thread while another
  is inside a call on it is still a race (2026-10-19). This replaces "Handles are
  flat" of 2026-10-19, where a handle was the object's address.
- **The program finalizes its statements.** Goose has no destructors, so a statement
  left open when an error leaves `run` stays open until the program finalizes it, and
  `close` returns `false`, leaving the connection open, while one is. `finalize`,
  `reset`, `clear_bindings`, and `close` never fail, so they run anywhere, for
  cleanup (2026-10-19).
- **The transaction helper is deferred.** `sqlite::transaction` runs `BEGIN`, the
  block, and `COMMIT`, and rolls back when the block or the `COMMIT` fails. A deferred
  `BEGIN` suits one writer per database, the layout above; with several writers,
  `BEGIN IMMEDIATE` avoids a deadlock that ends in `BUSY` (2026-10-19).
- **A transaction inside another is a savepoint.** When the connection is already in a
  transaction, whether `transaction` or `exec(db, "BEGIN")` began it, `transaction`
  runs a `SAVEPOINT`, the block, and the savepoint's `RELEASE`. When the block or the
  `RELEASE` fails, it runs `ROLLBACK TO` and `RELEASE`, which undo only the inner
  block's changes, and returns the error; the outer transaction goes on, and its own
  failure undoes the inner block's released changes too. This is what Drizzle and other ORMs do, so a function that opens a transaction
  can be called from inside another. goose-postgres's task 004 takes the same rule,
  where a second `BEGIN` would only warn and go on inside the first transaction, so a
  program's transactions behave the same on either database.

  Each savepoint has a name of its own, `goose_sqlite_<n>`. SQLite refuses to release a
  savepoint while a statement that writes is unfinished, such as an
  `INSERT ... RETURNING` at a row, so a block that fails with one leaves its savepoint
  open after the `ROLLBACK TO`. With one name for every depth, the enclosing
  transaction's `ROLLBACK TO` then took that leftover, the most recent of the name, and
  the outermost `COMMIT` kept the rows it had failed to undo. With its own name, a
  rollback or release reaches its own savepoint and takes every one inside it along.
  `<n>` comes from one counter in the shim, under the handle table's mutex: Goose
  threads share no memory, a connection can cross them, and `Db` is a flat handle with
  no place for a count. The cost is that lock and a formatted name per nested
  transaction. Resetting the unfinished statement instead was rejected: a statement the
  program prepared is the program's to reset. This replaces one name, `goose_sqlite`,
  for every depth, of 2026-10-19 (2026-12-20).

  After an error for which SQLite ends the whole transaction, such as an
  `OR ROLLBACK` conflict or a full disk, the savepoint is gone with it, and the inner
  `transaction` fails the enclosing block with the error rather than return it. Were
  the outer block to go on, each later statement would run outside any transaction
  and commit on its own: the partial commit a transaction exists to prevent. ORMs
  avoid it because the error throws through the outer block too. The trade-off:
  `transaction` can now fail its caller, so it compiles only inside a `run` or another
  transaction, where before it also compiled outside one. Most programs already have
  one there, since `open` needs it too; a thread handed a `Db` wraps its transaction
  in a `run` (2026-10-19). This replaces "The transaction helper is
  deferred, and doesn't nest" of 2026-10-19, where the inner `BEGIN` failed.
- **A `return` out of a transaction's block rolls back.** The return passes through
  `transaction`, whose `defer` runs the `ROLLBACK`, or a nested block's `ROLLBACK TO`
  and `RELEASE`, as for a block that fails. It doesn't commit, because the `defer`
  can't report a `COMMIT` that fails: its body may not use `return ... from` (Goose
  spec §6.6), and the caller is already returning. The trade-off: a program that
  returns a value from inside the block and means to keep its changes loses them, so it
  sets a variable and lets the block end. This replaces the rule never to return out of
  the block, which left the connection in the transaction (2026-12-20).

  A coroutine may not hold a pending `defer` across a `yield` or a call of a coroutine
  (Goose spec §7.16, "At a yield", rule 4). If the package ever offers a coroutine API,
  one that yields, the `defer` in `transaction`, the one in `query`, and those in the
  functions `migrate` calls, which finalize their statements, must be restructured, not
  carried over (2026-12-20).
- **A query finishes its statement on every way out.** A `defer`, set before the first
  bind, resets a kept statement and clears its bindings, or finalizes one that isn't
  kept, when the block returns out, a `return ... from` passes through, or a bind fails,
  as when the query ends or fails at a step. A statement that writes, left at a row,
  made every later `COMMIT` on the connection fail with `BUSY` until the same SQL ran
  again; one left after a failed bind kept its earlier values for the next query, or
  kept the connection from closing. The `defer` runs before that of a `transaction`
  around the query, so the savepoint can be released. The trade-off:
  an error the statement would report only as it finishes is lost when the block leaves
  early, since a `defer` can't fail its caller. This replaces leaving the statement
  where it stopped until its next use (2026-12-20).

  A query inside the block of one with the same SQL gets a statement of its own, which
  isn't kept. The two shared the kept one, so the inner query reset the outer, which
  began again with its parameters NULL, and ended early or never. Since every query
  resets its statement, a kept one at a row (`sqlite3_stmt_busy`) is in use by an
  enclosing query. The cost is a prepare for each such inner query, and that check for
  each use of a kept statement (2026-12-20).
- **The migrator reads and writes drizzle-orm's layout and table.** Folders named
  `yyyyMMddHHmmss_name` holding a `migration.sql`, and each applied file's name and
  SHA-256 in `__drizzle_migrations`, created with drizzle-orm's text: that of
  `1.0.0-rc.4`'s libsql migrator, the driver snowtime uses, whose columns are indented
  a tab less than its other drivers'. snowtime-native's `migrations.rs` does the same,
  and its rules are taken whole: foreign keys off around the run and
  `foreign_key_check` before `COMMIT`, a recorded file that changed or is gone refuses
  the start, and roll
  forward only. One database file then opens in a Drizzle program, in
  snowtime-native, and in a Goose port, and each skips what the others applied
  (Plod's task 069) (2026-12-19).

  Every pending migration runs in one `BEGIN IMMEDIATE` transaction, as drizzle-orm's
  and snowtime-native's migrators run them, rather than one transaction each: a
  failed start leaves the database as it was, never part-way along, unless the
  `ROLLBACK` itself fails, which the error then says. The trade-off is
  that a later migration's failure also undoes the earlier ones of the same run, which
  then run again on the next start.

  Each file runs whole, in one `exec`, rather than split at `--> statement-breakpoint`
  as drizzle-orm splits it. SQLite runs every statement of the text, and reads the
  marker lines as comments; a split by searching for the marker's bytes would also cut
  a comment or a string literal that holds the marker, and run what follows it. The
  trade-off: each statement must end in `;`, as drizzle-kit writes them. A file must not
  end the transaction, `VACUUM`, or change `journal_mode`. `migrate` runs each file in
  a savepoint and records it after: a `COMMIT`, `END`, or `ROLLBACK` in the file ends
  the savepoint, so its `RELEASE` fails, even when the file begins a new transaction,
  and `migrate` fails with `MISUSE`. What ran by then may be committed, but the file
  isn't recorded, so the next start runs it again and fails as loudly. Recording the
  file before it runs, and checking its row after, was tried and dropped: a `COMMIT`
  in the file committed the row, so a failure after it left a file recorded that
  never finished (2026-12-20).

  Two migrations may not share a time. drizzle-orm 1.0.0-rc.4 sorts the folders with
  `localeCompare`, which can order `_add1` and `_add_2` after the same time other than
  bytes do; with each time once, the digits decide, and the two orders agree
  (2026-12-20).

  The recorded rows, by id, must be the list's first migrations, in its order, each
  once and named. drizzle-orm applies any migration whose name it hasn't recorded, so
  one merged in with an earlier time than the last applied runs later out of order;
  `migrate` refuses that gap instead, so the database's history is the list's. The
  trade-off: such a migration is renamed to a later time before it ships, and a
  database where drizzle-orm applied one out of order doesn't open here. drizzle-orm
  names every row when it adds the `name` column, so a row with no name is a fault,
  not a legacy row (2026-12-20).

  The files are a list the program compiles in with `embed_file`, not a directory
  read at run time, so a deployed program carries its schema and needs no files beside
  it. `migrate` checks that the list is in the order of its names rather than sort it.

  It is a module of its own, `sqlite.migrate`, because it needs SHA-256, which
  goose-hash has and Goose's stdlib doesn't: a program that imports only `sqlite`
  still needs no other package. goose-postgres can take the same layout and table
  later; what the two would share is small (the order check, the hash, and the dates),
  and the transaction and the foreign-key handling differ, so no package of its own
  for it yet (Plod's task 069, open question 1) (2026-12-19).

## Proposed

None.

## Open

- How long `goose build` takes on Windows, with MSVC and with `clang-cl`.
