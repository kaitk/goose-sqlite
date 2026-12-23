# Architecture

How goose-sqlite works, for its users. The decisions behind it, each with its reason and
what was weighed against it, are in [decisions](decisions.md); measurements are in
[results](results.md).

## Three layers

A program imports `sqlite`, the Goose API in `sqlite.goose`. Its `extern fn`s call the
shim in `shim/sqlite.c`, which adapts SQLite's C interface to what crosses Goose's
foreign-function boundary: handles as integers, text and blobs as `u8[:]` slices in
and appended to a `u8[>..]` out, and SQLite's result codes. Under the shim is SQLite
itself, the amalgamation in `vendor/sqlite/`.

`goose build` compiles the shim and the amalgamation from the package's sidecar,
`sqlite.build`, with SQLite's compile-time options, and links them into the program. A
program needs no system SQLite and no C of its own. The first build with a C compiler
compiles SQLite, which takes 10 s or more; `goose build` keeps it under `GOOSE_HOME`, and
later builds reuse it ([results](results.md#build-times)).

## Errors

A call that can fail runs inside `sqlite::run` or `sqlite::transaction`. When SQLite
returns an error, the call leaves through `return ... from run`, skipping the rest of
the block, and `run` returns it as a one-element `sqlite::Error[]`; when the block
finishes, `run` returns an empty array:

```goose
let failed = sqlite::run() {
    let db = sqlite::open(path);
    sqlite::exec(db, "CREATE TABLE IF NOT EXISTS t (n INTEGER)");
};
for e in failed { print(e.code, ": ", e.message); }
```

An `Error` holds SQLite's extended result code, such as 2067 for
`SQLITE_CONSTRAINT_UNIQUE`, and a message: the connection's (`sqlite3_errmsg`), or
SQLite's text for the code where the connection has none. `sqlite::primary(code)` gives
the primary code, `sqlite::CONSTRAINT` for 2067. The package's own misuse errors, such
as two statements passed to `prepare`, use `sqlite::MISUSE` or `sqlite::RANGE`, and
`sqlite::fail(message)` ends a block with the program's own error, `sqlite::FAILED`.

The compiler checks the rule: a call that can fail, made outside `run` or
`transaction`, doesn't compile. The innermost `run` catches. `finalize`, `reset`,
`clear_bindings`, `close`, and the reads that can't fail run anywhere, so cleanup after
an error needs no `run`.

Goose has no destructors, so a statement that is open when an error leaves `run` stays
open until the program finalizes it, and `close` returns `false`, leaving the
connection open, until every statement on it is finalized. Keep the handles where the
cleanup can reach them: declare them outside the `run`, prepare inside it, and
finalize after it, whether it failed or not. Finalizing a `Stmt {}` never prepared
does nothing:

```goose
var db = sqlite::Db {};
var s = sqlite::Stmt {};
let failed = sqlite::run() {
    db = sqlite::open(path);
    s = sqlite::prepare(db, "INSERT INTO t (n) VALUES (?)");
    sqlite::bind_i64(s, 1, 7);
    while sqlite::step(s) {}
};
sqlite::finalize(s);
sqlite::close(db);
for e in failed { print(e.code, ": ", e.message); }
```

## Connections and statements

- `sqlite::open(path, flags, foreign_keys)` opens a database file, or `":memory:"`,
  with `sqlite::READ_WRITE | sqlite::CREATE` by default, or `sqlite::READ_ONLY`.
  Extended result codes are on. Foreign keys are enforced, as in rusqlite's `bundled`
  build, unlike SQLite's own default; `foreign_keys` false turns them off for that
  connection. SQLite's defensive mode is on and `trusted_schema` off, so SQL can't
  corrupt the file on purpose, such as by writing `sqlite_schema`, and a schema from
  an untrusted file can't call functions with side effects from its views and
  triggers. Pragmas such as `journal_mode = WAL` are set with `exec`; SQLite's
  defaults apply otherwise.
- `sqlite::exec(db, sql)` runs every statement in `sql` and discards rows: a schema,
  or pragmas. It takes no parameters, so never build its SQL from values a user or
  another system supplied: prepare a statement and bind them, which SQLite never
  reads as SQL.
- `sqlite::prepare(db, sql)` prepares one statement, a `sqlite::Stmt`. Trailing spaces
  and comments are allowed; a second statement is a `MISUSE` error.
- `bind_i64`, `bind_f64`, `bind_text`, `bind_blob`, and `bind_null` bind parameter
  `i`, counting from 1; `sqlite::parameter(s, ":name")` gives a named parameter's
  index. SQLite copies text and blobs, so the slice can change after the call. An
  index the statement has no parameter for, including one past SQLite's 32-bit
  `int`, fails with `RANGE`.
- `sqlite::step(s)` runs to the next row and returns `true` there, or `false` when the
  statement is done. `reset` makes it ready to run again, keeping its bindings, and
  `clear_bindings` sets them to NULL.
- Step a statement until `step` returns `false`, above all an `INSERT`, `UPDATE`, or
  `DELETE`, and one with `RETURNING`. Some errors come only as the statement finishes,
  after its last row: a deferred foreign key, or a `BUSY` at the commit of a statement
  outside a transaction. `reset` and `finalize` never fail, so they report nothing, and
  resetting a statement before it is done can undo its change without a word
  ([SQLite's `sqlite3_reset`](https://sqlite.org/c3ref/reset.html)).
  `test/statements/step_to_done.goose` shows both.
- Column `i` of the current row, counting from 0: `column_type` (`INTEGER`, `FLOAT`,
  `TEXT`, `BLOB`, or `NULL`), `is_null`, `column_i64`, `column_f64`, and `column_text`
  and `column_blob`, which append the bytes to a `u8[>..]` the caller owns. A value of
  another type is converted as SQLite converts it; NULL reads as 0 and as no bytes.
  A column the statement doesn't have, including one past a 32-bit `int`, reads as
  NULL.
- A `Db` or `Stmt` is a handle into the shim's table, and copies of it are the same
  handle. Once `close` or `finalize` frees the object, through any copy, every copy is
  stale: a call that can fail fails with `MISUSE` ("no open connection" or "no
  prepared statement"), `close` returns `false`, `finalize`, `reset`, and
  `clear_bindings` do nothing, and the reads give 0, NULL, or no bytes. A stale handle
  never reaches freed memory, and the same holds for a `Db {}` or `Stmt {}` never
  opened.
- `changes`, `last_insert_rowid`, `in_transaction`, and `version` are SQLite's calls
  of those names.
- `busy_timeout(db, ms)` makes a connection that finds another holding a lock wait up
  to `ms` milliseconds, clamped to 2,147,483,647, about 24.8 days, before it fails with
  `BUSY`; 0 or less fails at once, the default. It is SQLite's
  `sqlite3_busy_timeout`, whose handler sleeps 1, 2, 5, 10 ms and more between tries,
  so `PRAGMA busy_timeout` reads the value, and setting the pragma changes it.
- `busy_timeout_yielding(db, ms)` waits as long, with a handler of the shim's: it
  yields the CPU for its first 64 tries, then sleeps a millisecond a try, until `ms`
  have passed since its first try. A commit holds the lock for tens of microseconds,
  and a thread that serves requests answers nothing while it sleeps
  ([results](results.md#busy-handlers)). `PRAGMA busy_timeout` reads 0 while it is
  set, and setting the pragma replaces it with SQLite's handler.

## Queries on a connection

A `sqlite::Conn` is a flat handle wrapping a `Db`, backed by a statement cache on the
connection in the shim, so a program writes a query as its SQL and its values, as
goose-postgres's facade does:

```goose
var c = sqlite::Conn { db: sqlite::Db {}, .. };
let failed = sqlite::run() {
    c.db = sqlite::open(path);
    sqlite::query(c, "SELECT id, text FROM note WHERE id > ?", 10) { r =>
        print(sqlite::int(r, 0), " ", sqlite::text(r, 1));
    };
    let n = sqlite::exec(c, "UPDATE note SET text = ? WHERE id = ?", "hi", 7);
};
sqlite::close(c);
```

Copying a `Conn` is harmless: every copy names the same connection and the same
statement cache, as a copy of `Db` names the same `sqlite3*`, so a `Conn` can be passed
by value, through an untyped parameter, stored in a struct field, or sent across
`thread_spawn`. `sqlite::statements(c)` returns how many statements the connection
currently keeps.

- `query` finds the statement whose SQL is the same bytes, or prepares one and keeps
  it, up to 32 statements and 8 KiB of their SQL. Past either, and inside the block of
  a query of the same SQL, whose statement is in use, it prepares the SQL each time and
  finalizes it after. It takes up to ten arguments and binds them in order, from 1: an
  `i64`, an `f64`, a `bool` as 1 or 0, text as a `u8[:]`, `sqlite::bytes(data)` for a
  blob (any byte slice, including fixed arrays such as `u8[32]`, bound through
  `bind_blob`), `sqlite::NO_VALUE` for NULL, or `sqlite::list(values)` for a slice whose
  elements bind in order (including a slice of `sqlite::Bytes`). Before binding, it
  compares the total parameter count with `parameter_count(s)` and fails with `MISUSE`
  if they differ, so an omitted parameter never runs silently as NULL. It steps the
  statement to its end, calling the block with each row, and then resets it and clears
  its bindings, so a kept statement holds no read snapshot between queries.
- For an `IN (...)` list from a slice, `sqlite::placeholders(values.len)` writes
  `"?, ?, ?"` and `sqlite::list(values)` binds each element in `query` or `exec` (one
  argument per list, even when the list holds more than ten values). For an empty slice
  (or `n <= 0`), `placeholders` returns `""` and `list` binds nothing, so SQLite runs
  `IN ()`, which is false (no rows), or `NOT IN ()`, which is true. Each distinct list
  length produces its own SQL string, cached up to the `Conn`'s limit.
- The block reads the row's columns with `int`, `real`, `text`, `blob`, and
  `is_null`, as the `column_` calls do. A row is valid only inside the block.
- A block may leave the query early, by `return`, `sqlite::fail`, or failing the route
  around it: `query` resets or finalizes the statement on the way out, before a
  `transaction` around it rolls back. Outside a transaction, an `INSERT ... RETURNING`
  left at a row commits then, or, inside the block of another query that writes, once
  that one finishes. An error it meets only as it finishes is lost, as with `reset`
  (above): to be told of one, let the query run to its end.
- `exec` runs `query` with an empty block and returns `changes`.
- `close(c)` finalizes every statement `c` kept and closes `c.db`.

## Transactions

`sqlite::transaction(db) { ... }` runs `BEGIN`, the block, and `COMMIT`. When a call in
the block fails, the block calls `fail`, or the `COMMIT` fails, it rolls back and
returns the error; otherwise it returns an empty array. It must be called inside a
`run` or another transaction, as the calls in its block are: nested, it can fail the
enclosing block (below).

**A `return` out of a transaction's block rolls it back,** as does a `return ... from` a
function around it. A block's `return` returns from the function around the block, so
`transaction` returns nothing to it, and a `defer` in `transaction` undoes the block's
changes on the way out. Only a block that reaches its end commits: to leave early and
keep the changes, set a variable and let the block end.
`test/transactions/return_out.goose` shows the rollback.

`BEGIN` is deferred: the first read takes the snapshot, and the first write the write
lock. That suits one writer per database. Where several connections write, a
transaction that reads and then writes can fail with `BUSY` when it tries to take the
lock; `busy_timeout` makes a connection wait for a lock rather than fail at once.

A transaction inside another, whether `transaction` or `exec(db, "BEGIN")` began the
outer one, is a savepoint: `SAVEPOINT goose_sqlite_<n>`, the block, and
`RELEASE goose_sqlite_<n>`, which keeps the inner block's changes for the outer
`COMMIT`. `<n>` is a number no other savepoint of the process has. When the inner block
or its `RELEASE` fails, `ROLLBACK TO goose_sqlite_<n>` undoes only the inner block's
changes, the inner `transaction` returns the error, and the outer transaction goes on.
When the outer one then fails, it undoes the inner changes too. Transactions nest to any
depth, each undoing only its own. The program's own savepoints can have any name but
`goose_sqlite_` and a number, in upper or lower case: SQLite compares savepoint names
without regard to case.

Some errors make SQLite end the whole transaction, savepoints and all: an `OR ROLLBACK`
conflict clause, a full disk, or an I/O error. After one inside a nested transaction,
the inner `transaction` doesn't return the error: it fails the enclosing block with it,
as a call that fails does, so the outer block stops at the inner call rather than go
on outside any transaction, where each later statement would commit on its own. The
outer `transaction` returns the error, with nothing left to roll back. The error goes
to the innermost `run` around the inner call, which is the outer transaction's unless
the program wraps the inner call in a `run` of its own.

What `transaction` doesn't guard against:

- **An error the block catches itself is committed around.** A `run` inside the block
  catches the error of a call in it, so `transaction` never sees it, and commits
  everything else the block did, before and after the failed call. SQLite undoes only
  the failed statement's own changes. A block that catches an error and goes on
  commits the rest, which is what it asked for; one that means to give up calls
  `fail`, or uses a nested `transaction`, whose failure undoes the inner block's
  changes.
- **A statement that writes, left unfinished, stops every commit.** SQLite fails each
  `SAVEPOINT`, `RELEASE`, and `COMMIT` on the connection with `BUSY` while an
  `INSERT ... RETURNING`, say, stands at a row. A rollback works, but doesn't finish the
  statement. `query` and `exec` on a `Conn` finish their own on every way out. One the
  program prepared is its own to step to the end, `reset`, or `finalize`, also when the
  block fails or returns out: `defer sqlite::finalize(s);` after `prepare` covers every
  way out. `test/transactions/unfinished.goose` shows it.
- **A nested block that catches the error SQLite ended the transaction after, and then
  returns out.** The rollback on the way out can't fail the enclosing block, which goes
  on outside any transaction until its own `COMMIT` fails.

## Migrations

`sqlite.migrate`, a module of its own, applies a program's SQL files at startup. Only a
program that imports it needs goose-hash, for SHA-256; the root file declares both:

```goose
import sqlite from "github.com/kaitk/goose-sqlite@<tag>";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.10";

let MIGRATIONS = [
    sqlite::Migration {
        name: "20260101000000_init",
        sql:  embed_file("migrations/20260101000000_init/migration.sql"),
    },
];

// inside sqlite::run, on the writer's connection
sqlite::busy_timeout(db, 5000);
let applied = sqlite::migrate(db, MIGRATIONS);
```

Set a `busy_timeout` before `migrate`: a program that starts while another holds the
write lock, migrating, otherwise fails with `BUSY` at once.

The layout is drizzle-kit's: a folder per migration, named by its time in UTC,
`yyyyMMddHHmmss`, and a name, holding a `migration.sql`. `migrate` runs each file
whole, as one `exec`: each statement ends in `;`, and SQLite reads drizzle-kit's
`--> statement-breakpoint` lines as comments. `embed_file` compiles each file into the
program, so it needs no files at run time. The list is in the order of the names, which
`migrate` checks, and no two names share a time.

A migration must not control the transaction it runs in: no `BEGIN`, `COMMIT`, `END`,
or `ROLLBACK`, no `VACUUM`, and no change of `journal_mode`. `BEGIN` and `VACUUM` fail
inside the transaction with SQLite's own error. `migrate` runs each file in a
savepoint, which a `COMMIT`, `END`, or `ROLLBACK` ends with the transaction, even when
the file begins another: the `RELEASE` after the file then fails, and `migrate` fails
with `MISUSE`, naming the file, unless a statement after the `COMMIT` failed first,
which keeps its own error. What ran before may be committed by then, but the file
isn't recorded, so the next start runs it again. `foreign_keys` is set back to what
it was in either case.

`migrate` records each migration it applies in `__drizzle_migrations`, as drizzle-orm's
SQLite migrator does: the name, the SHA-256 of the file's bytes in hex, the folder's time
as `created_at` in milliseconds, and `applied_at` as JavaScript's `toISOString` gives it.
It creates the table with drizzle-orm's text, so a database either program migrated
opens in the other, and each skips what the other applied.

A run goes like this:

1. Refuse, before anything, a name that doesn't start with a real time, a list out of
   order, two names with the same time, or a call inside a transaction, where SQLite
   ignores `foreign_keys`.
2. Turn foreign keys off, and `BEGIN IMMEDIATE`, so a rebuilt table (create, copy,
   drop, rename, SQLite's way to change a column) doesn't cascade a delete to its
   children or fail on them.
3. Refuse unless the recorded rows, by id, are the list's first migrations, in its
   order, each once, with its file unchanged: a row no longer in the list, a file that
   changed, a row recorded twice, a row with no name, and a migration skipped while a
   later one ran are each listed in the error. A mistake is fixed by a new migration,
   never by editing one that ran.
4. Run each of the rest of the list whole, in a savepoint, then record it. An error
   names the migration.
5. When it applied any, run `PRAGMA foreign_key_check`, and fail with `CONSTRAINT` at
   the first row whose key points nowhere. A broken key from before doesn't stop a
   start that applies nothing.
6. `COMMIT`, and turn foreign keys back on if they were on.

Every migration of a run commits together, or none does: any failure rolls back the
whole run, and the database is as it was, unless a file ended the transaction (above)
or the `ROLLBACK` fails. `migrate` returns how many it applied, and fails as any call
does, with SQLite's error or with `FAILED` and a message of its own.
When the `ROLLBACK` or restoring `foreign_keys` fails too, the error keeps the first
failure's code and appends the second's message. After a failed `ROLLBACK`, the
connection is still in the transaction, with foreign keys off, and the error says so:
end it with `exec(db, "ROLLBACK")`, then turn foreign keys back on.

## Threads

SQLite's calls block until SQLite is done, and the package starts no threads. A query
the page cache answers is CPU work, which Plod runs in the route, on the worker; work
long enough to hold up the worker's other connections goes on a lane.

Give each thread a connection of its own, and keep the statements prepared on it on
that thread. A connection is opened serialized (`SQLITE_OPEN_FULLMUTEX`) unless the
flags include `sqlite::NO_MUTEX`: it takes its mutex on each call, so two threads that
do use one connection at once wait for each other, and SQLite's memory stays sound,
but they take turns and gain nothing. The mutex costs about 10 ns a call, uncontended
([results](results.md#connection-mutex)), and a query makes a call per column it
reads. A connection that one thread uses alone, as a Plod worker's, is opened with
`NO_MUTEX`; two threads using such a connection at once corrupt it.
A `Db`, `Conn`, or `Stmt` is a flat handle that can cross `thread_spawn` or a queue, to
hand a connection over. Closing a connection or finalizing a statement while another
thread is inside a call on it is still a race the package doesn't guard.

The layout the package is built for is one writer and several readers on a database
in WAL mode, each a thread with a connection of its own: the writer opens the file
read-write and sets `journal_mode = WAL`, and each reader opens it with
`sqlite::READ_ONLY`. A reader's transaction reads one snapshot from its first read to
its end, and the writer commits without waiting for readers.

## SQLite's build

The amalgamation is SQLite 3.54.1, unchanged ([development](development.md#sqlite)).
`sqlite.build` builds it with SQLite's recommended options, except where
[decisions](decisions.md) says why not:

| Option | Effect |
|---|---|
| `SQLITE_THREADSAFE=2` | Connections on several threads; the shim opens each with its mutex on (`SQLITE_OPEN_FULLMUTEX`), unless the flags include `NO_MUTEX` |
| `SQLITE_DQS=0` | A double-quoted string is an identifier only, never a string literal |
| `SQLITE_DEFAULT_MEMSTATUS=0` | No memory statistics, for faster allocation |
| `SQLITE_DEFAULT_WAL_SYNCHRONOUS=1` | `synchronous = NORMAL` in WAL mode: a power loss can lose the last commits, never the database |
| `SQLITE_LIKE_DOESNT_MATCH_BLOBS` | `LIKE` and `GLOB` are false for a blob |
| `SQLITE_OMIT_DECLTYPE` | No declared column types on result columns |
| `SQLITE_OMIT_DEPRECATED` | No deprecated interfaces |
| `SQLITE_OMIT_PROGRESS_CALLBACK` | No progress handler |
| `SQLITE_OMIT_SHARED_CACHE` | No shared-cache mode |
| `SQLITE_OMIT_AUTOINIT` | The shim initializes SQLite before each open |
| `SQLITE_STRICT_SUBTYPE=1` | An error for a function that sets a subtype it didn't declare |
| `SQLITE_OMIT_LOAD_EXTENSION` | No extensions loaded at run time |
| `SQLITE_MAX_WORKER_THREADS=0` | SQLite starts no threads of its own |
| `SQLITE_DEFAULT_FOREIGN_KEYS=1` | Foreign keys enforced unless `open` turns them off |

No optional extension is built in: no FTS5, R*Tree, math functions, or session
extension. The JSON functions are part of SQLite's core.
