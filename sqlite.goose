// SQLite, over the amalgamation in vendor/sqlite/ and the shim in
// shim/sqlite.c. Every call blocks until SQLite is done, and the package
// starts no threads: a program runs it on a thread of its own, such as a
// Plod lane. A connection, and the statements prepared on it, belong to
// one thread at a time (docs/architecture.md).
//
//   let failed = sqlite::run() {
//       let db = sqlite::open("app.db");
//       sqlite::exec(db, "CREATE TABLE IF NOT EXISTS t (n INTEGER)");
//       let s = sqlite::prepare(db, "SELECT n FROM t WHERE n > ?");
//       sqlite::bind_i64(s, 1, 10);
//       while sqlite::step(s) { print(sqlite::column_i64(s, 0)); }
//       sqlite::finalize(s);
//       sqlite::close(db);
//   };
//   for e in failed { print(e.code, ": ", e.message); }
//
// A call that fails leaves through `return ... from sqlite::run`, so each
// one runs inside run or transaction, or the program doesn't compile.
// finalize, reset, clear_bindings, and close never fail, and so run
// anywhere, for cleanup after an error.
//
// Each function that can fail has an untyped parameter, so it is checked only
// where a program calls it: `goose check` of this file alone checks a fully
// typed function as a caller of fail outside run, and rejects it.
namespace sqlite;

import std;

// A connection: a handle to SQLite's sqlite3 in the shim's table, freed only
// by close. Flat, so it crosses thread_spawn and queues; best used by one
// thread at a time. Once it is closed, every copy of it is stale: a call that
// can fail fails with MISUSE, and the rest read as nothing.
struct Db { id: i64 = 0 }

// A prepared statement on a connection: a handle to a sqlite3_stmt, freed
// only by finalize, after which every copy is stale, as a Db's.
struct Stmt { id: i64 = 0 }

// Why a call failed: SQLite's extended result code, or FAILED for fail, and
// a message (sqlite3_errmsg, or sqlite3_errstr where SQLite set none).
struct Error { code: i32, message: u8[] }

// open's flags, SQLite's SQLITE_OPEN_* values. Pass READ_ONLY, READ_WRITE,
// or READ_WRITE | CREATE, and NO_MUTEX for a connection that one thread uses
// alone, which then takes no lock on each call. Without NO_MUTEX, two threads
// that use one connection at once wait for each other.
let READ_ONLY:  i32 = 1;
let READ_WRITE: i32 = 2;
let CREATE:     i32 = 4;
let NO_MUTEX:   i32 = 32768;

// column_type's answers, SQLite's fundamental datatypes.
let INTEGER: i32 = 1;
let FLOAT:   i32 = 2;
let TEXT:    i32 = 3;
let BLOB:    i32 = 4;
let NULL:    i32 = 5;

// Result codes an Error may hold, as primary(code) gives them; the full list
// is SQLite's (sqlite.org/rescode.html).
let OK:         i32 = 0;
let ERROR:      i32 = 1;
let BUSY:       i32 = 5;
let LOCKED:     i32 = 6;
let READONLY:   i32 = 8;
let CONSTRAINT: i32 = 19;
let MISUSE:     i32 = 21;
let RANGE:      i32 = 25;
let ROW:        i32 = 100;
let DONE:       i32 = 101;
// fail's code: the program's own error, not SQLite's.
let FAILED: i32 = -1;

extern fn open_c(path: const u8[:], flags: i32, db: i64&) -> i32 = "sq_open";
extern fn close_c(db: i64) -> i32 = "sq_close";
extern fn errcode_c(db: i64) -> i32 = "sq_errcode";
extern fn errmsg_c(db: i64, out: u8[>..]&) = "sq_errmsg";
extern fn errstr_c(rc: i32, out: u8[>..]&) = "sq_errstr";
extern fn exec_c(db: i64, sql: const u8[:]) -> i32 = "sq_exec";
extern fn prepare_c(db: i64, sql: const u8[:], stmt: i64&, used: i64&) -> i32 = "sq_prepare";
extern fn finalize_c(stmt: i64) -> i32 = "sq_finalize";
extern fn reset_c(stmt: i64) -> i32 = "sq_reset";
extern fn clear_bindings_c(stmt: i64) -> i32 = "sq_clear_bindings";
extern fn cache_take_c(db: i64, sql: const u8[:], stmt: i64&) -> i32 = "sq_cache_take";
extern fn cache_put_c(db: i64, sql: const u8[:], stmt: i64) -> bool = "sq_cache_put";
extern fn cache_release_c(stmt: i64) = "sq_cache_release";
extern fn cache_clear_c(db: i64) = "sq_cache_clear";
extern fn cache_count_c(db: i64) -> i64 = "sq_cache_count";
extern fn exec_stmt_c(stmt: i64, changes: i64&) -> i32 = "sq_exec_stmt";
extern fn db_of_c(stmt: i64) -> i64 = "sq_db_of";
// Each index and ms crosses as an i64, and the shim checks its range before
// converting it to SQLite's int.
extern fn bind_int64_c(stmt: i64, i: i64, v: i64) -> i32 = "sq_bind_int64";
extern fn bind_double_c(stmt: i64, i: i64, v: f64) -> i32 = "sq_bind_double";
extern fn bind_text_c(stmt: i64, i: i64, v: const u8[:]) -> i32 = "sq_bind_text";
extern fn bind_blob_c(stmt: i64, i: i64, v: const u8[:]) -> i32 = "sq_bind_blob";
extern fn bind_null_c(stmt: i64, i: i64) -> i32 = "sq_bind_null";
extern fn bind_index_c(stmt: i64, name: const u8[:]) -> i32 = "sq_bind_index";
extern fn bind_count_c(stmt: i64) -> i32 = "sq_bind_count";
extern fn step_c(stmt: i64) -> i32 = "sq_step";
extern fn column_count_c(stmt: i64) -> i32 = "sq_column_count";
extern fn column_type_c(stmt: i64, i: i64) -> i32 = "sq_column_type";
extern fn column_int64_c(stmt: i64, i: i64) -> i64 = "sq_column_int64";
extern fn column_double_c(stmt: i64, i: i64) -> f64 = "sq_column_double";
extern fn column_text_c(stmt: i64, i: i64, out: u8[>..]&) -> i32 = "sq_column_text";
extern fn column_blob_c(stmt: i64, i: i64, out: u8[>..]&) -> i32 = "sq_column_blob";
extern fn column_name_c(stmt: i64, i: i64, out: u8[>..]&) = "sq_column_name";
extern fn changes_c(db: i64) -> i64 = "sq_changes";
extern fn last_insert_rowid_c(db: i64) -> i64 = "sq_last_insert_rowid";
extern fn busy_timeout_c(db: i64, ms: i64) -> i32 = "sq_busy_timeout";
extern fn busy_timeout_yielding_c(db: i64, ms: i64) -> i32 = "sq_busy_timeout_yielding";
extern fn autocommit_c(db: i64) -> bool = "sq_autocommit";
extern fn savepoint_c() -> i64 = "sq_savepoint";
extern fn version_c(out: u8[>..]&) = "sq_version";

// Runs F, and returns an empty array when it returned, or the error that a
// call inside it failed with. F's results are discarded; it writes what it
// reads into variables of the caller's. The innermost run catches.
fn run<F>() -> Error[] {
    F();
    return [];
}

// Runs F in a transaction on db: BEGIN, then F, then COMMIT. When F, or the
// COMMIT, fails, rolls back and returns the error; else returns an empty
// array. BEGIN is deferred: a read takes the snapshot, and the first write
// takes the write lock. Inside a transaction already, F runs in a savepoint
// instead: RELEASE keeps its changes for the outer COMMIT, and a failure rolls
// back only F's changes and leaves the outer transaction going. When SQLite
// has ended the whole transaction after the failure, the error fails the
// enclosing run instead, so the outer block goes no further. A return out of
// F's block, which skips the COMMIT, rolls back too (docs/architecture.md,
// "Transactions").
fn transaction<F>(db: Db) -> Error[] {
    let nested = !autocommit_c(db.id);
    // Each savepoint has a name of its own. A RELEASE fails while a statement
    // that writes is unfinished, so a rolled back savepoint can stay open, and
    // under a shared name the enclosing transaction's ROLLBACK TO would stop
    // at it.
    let savepoint = if nested { savepoint_c() } else { 0 };
    let failed = run() {
        if nested { exec(db, str("SAVEPOINT goose_sqlite_", savepoint)); } else { exec(db, "BEGIN"); }
        // Cleared once F's changes are kept.
        var undo = true;
        defer if undo { rollback(db, savepoint); };
        for e in run(F) { fail(e.code, e.message); }
        if nested { exec(db, str("RELEASE goose_sqlite_", savepoint)); } else { exec(db, "COMMIT"); }
        undo = false;
    };
    // Going on would run the outer block's later statements outside any
    // transaction, each committing on its own.
    if nested && autocommit_c(db.id) {
        for e in failed { fail(e.code, e.message); }
    }
    return failed;
}

// Leaves the innermost run, or a transaction, which rolls back, with an
// Error of code and message.
fn fail(code: i32, message: const u8[:]) {
    return [Error { code: code, message: str(message) }] from run;
}

// Leaves the innermost run with an Error of FAILED and message.
fn fail(message) { fail(FAILED, message); }

// The primary result code of an extended one: CONSTRAINT for a
// SQLITE_CONSTRAINT_UNIQUE, say.
fn primary(code: i32) -> i32 { code & 255 }

// SQLite's version, such as "3.54.1".
fn version() -> u8[>..] {
    var v: u8[>..] = [];
    version_c(v);
    return v;
}

// Opens the database file at path, a UTF-8 path or ":memory:", with flags:
// READ_WRITE | CREATE by default. Extended result codes are on, and so is
// foreign key enforcement, unless foreign_keys is false.
fn open(path, flags: i32 = READ_WRITE | CREATE, foreign_keys: bool = true) -> Db {
    var id: i64 = 0;
    let rc = open_c(path, flags, id);
    if rc != OK {
        var msg: u8[>..] = [];
        message(id, rc, msg);
        close_c(id);
        fail(rc, msg);
    }
    // SQLITE_DEFAULT_FOREIGN_KEYS=1 in sqlite.build turns enforcement on.
    if !foreign_keys {
        let off = exec_c(id, "PRAGMA foreign_keys = OFF");
        if off != OK {
            var msg: u8[>..] = [];
            message(id, off, msg);
            close_c(id);
            fail(off, msg);
        }
    }
    return Db { id: id };
}

// Closes db and returns true, or returns false and leaves it open while a
// statement prepared on it isn't finalized. False too when db is closed
// already.
fn close(db: Db) -> bool { close_c(db.id) == OK }

// Runs every statement in sql, discarding any rows: a schema, pragmas, or
// BEGIN and COMMIT.
fn exec(db: Db, sql) { check(db.id, exec_c(db.id, sql)); }

// Wait up to ms milliseconds for a lock another connection holds before a
// call fails with BUSY; 0 fails at once, the default. ms is clamped to 0
// through 2147483647, about 24.8 days, the most SQLite takes. This is
// SQLite's own handler, which sleeps between tries and which PRAGMA
// busy_timeout reads and sets.
fn busy_timeout(db: Db, ms: i64) { busy_timeout_c(db.id, ms); }

// busy_timeout with a handler that yields the CPU for its first 64 tries,
// then sleeps 1 ms a try, until ms have passed since the first. PRAGMA
// busy_timeout reads 0 while it is set, and setting that pragma replaces it.
fn busy_timeout_yielding(db: Db, ms: i64) { busy_timeout_yielding_c(db.id, ms); }

// The rows the last INSERT, UPDATE, or DELETE on db changed.
fn changes(db: Db) -> i64 { changes_c(db.id) }

// The rowid of the last row inserted on db, or 0.
fn last_insert_rowid(db: Db) -> i64 { last_insert_rowid_c(db.id) }

// Whether db is inside a transaction.
fn in_transaction(db: Db) -> bool { !autocommit_c(db.id) }

// Prepares sql, one statement, which may end in spaces after its semicolon.
// Fails with MISUSE for more than one, or none.
fn prepare(db: Db, sql) -> Stmt {
    var id:   i64 = 0;
    var used: i64 = 0;
    check(db.id, prepare_c(db.id, sql, id, used));
    if id == 0 { fail(MISUSE, "prepare: no statement"); }
    if trim(sql[used..]).len > 0 {
        finalize_c(id);
        fail(MISUSE, "prepare: more than one statement; exec runs several");
    }
    return Stmt { id: id };
}

// Frees s. Every copy of s is stale after; finalizing one again does nothing.
fn finalize(s: Stmt) { finalize_c(s.id); }

// Makes s ready to step from its first row again, keeping its bindings.
fn reset(s: Stmt) { reset_c(s.id); }

// Sets every parameter of s to NULL.
fn clear_bindings(s: Stmt) { clear_bindings_c(s.id); }

// Binds parameter i of s, counting from 1, to a value; fails with RANGE when s
// has no parameter i. Text must be UTF-8; SQLite copies text and blobs.
fn bind_i64(s: Stmt, i, v: i64) { check_stmt(s, bind_int64_c(s.id, i, v)); }
fn bind_f64(s: Stmt, i, v: f64) { check_stmt(s, bind_double_c(s.id, i, v)); }
fn bind_text(s: Stmt, i, v: const u8[:]) { check_stmt(s, bind_text_c(s.id, i, v)); }
fn bind_blob(s: Stmt, i, v: const u8[:]) { check_stmt(s, bind_blob_c(s.id, i, v)); }
fn bind_null(s: Stmt, i) { check_stmt(s, bind_null_c(s.id, i)); }

// The index of the parameter named name in s, such as ":id"; fails with
// RANGE when s has none of that name.
fn parameter(s: Stmt, name) -> i64 {
    let i = bind_index_c(s.id, name);
    if i < 0 { fail(MISUSE, NO_STMT); }
    if i == 0 { fail(RANGE, str("no parameter ", name)); }
    return i;
}

// The number of s's parameters: the largest index, when any are numbered.
fn parameter_count(s: Stmt) -> i64 { bind_count_c(s.id) }

// Runs s to its next row: true at a row, false when it is done. Step until
// it is done: some errors come only then, and reset reports none.
fn step(s) -> bool {
    let rc = step_c(s.id);
    if rc == ROW { return true; }
    if rc == DONE { return false; }
    check_stmt(s, rc);
    return false;
}

// The number of columns in s's rows.
fn column_count(s: Stmt) -> i64 { column_count_c(s.id) }

// Column i of the current row, counting from 0: its type (INTEGER, FLOAT,
// TEXT, BLOB, or NULL), or its value, converted as SQLite converts.
// column_text and column_blob append the bytes to out. A column s doesn't
// have reads as NULL.
fn column_type(s: Stmt, i: i64) -> i32 { column_type_c(s.id, i) }
fn is_null(s: Stmt, i: i64) -> bool { column_type(s, i) == NULL }
fn column_i64(s: Stmt, i: i64) -> i64 { column_int64_c(s.id, i) }
fn column_f64(s: Stmt, i: i64) -> f64 { column_double_c(s.id, i) }
fn column_text(s: Stmt, i, out: u8[>..]&) { check_stmt(s, column_text_c(s.id, i, out)); }
fn column_blob(s: Stmt, i, out: u8[>..]&) { check_stmt(s, column_blob_c(s.id, i, out)); }

// Appends the name of s's column i to out, or nothing for a column s doesn't
// have.
fn column_name(s: Stmt, i: i64, out: u8[>..]&) { column_name_c(s.id, i, out); }

// Appends rc's message to out: the connection's when its last error is rc,
// SQLite's text for the code otherwise.
fn message(db: i64, rc: i32, out: u8[>..]&) {
    if errcode_c(db) == rc { errmsg_c(db, out); } else { errstr_c(rc, out); }
}

fn check(db, rc: i32) {
    if rc == OK { return; }
    var msg: u8[>..] = [];
    message(db, rc, msg);
    fail(rc, msg);
}

let NO_STMT = "no prepared statement: finalized, or never prepared";

fn check_stmt(s, rc: i32) {
    if rc == OK { return; }
    let db = db_of_c(s.id);
    if db == 0 { fail(rc, NO_STMT); }
    check(db, rc);
}

// Rolls back what db's transaction holds, or, unless savepoint is 0, what that
// savepoint holds, those inside it included, and removes it. The savepoint
// stays open, holding nothing, while a statement that writes is unfinished.
// Does nothing outside a transaction: SQLite has already rolled back the whole
// of it after some errors.
fn rollback(db: Db, savepoint: i64) {
    if autocommit_c(db.id) { return; }
    if savepoint != 0 {
        exec_c(db.id, str("ROLLBACK TO goose_sqlite_", savepoint));
        exec_c(db.id, str("RELEASE goose_sqlite_", savepoint));
    } else {
        exec_c(db.id, "ROLLBACK");
    }
}

// A connection that prepares each statement once, on first use, and keeps it
// for the next call with the same SQL: query and exec take the SQL and its
// parameters, as goose-postgres's facade does. Build it on an open Db,
// `sqlite::Conn { db: sqlite::open(path), .. }`, and end it with close.
// Conn is a flat handle, as Db is: copies share the same connection and cache.
//
//   sqlite::query(c, "SELECT id, name FROM t WHERE n > ?", 10) { r =>
//       print(sqlite::int(r, 0), " ", sqlite::text(r, 1));
//   };
//   let n = sqlite::exec(c, "UPDATE t SET n = n + 1 WHERE id = ?", 7);
//
// Past STATEMENTS statements or STATEMENT_TEXT bytes of their SQL, and inside
// the block of a query of the same SQL, a query prepares its SQL each time and
// finalizes it after.
let STATEMENTS = 32;
let STATEMENT_TEXT = 8192;

struct Conn { db: Db }

// The number of statements currently kept in c's cache.
fn statements(c: Conn) -> i64 { cache_count_c(c.db.id) }

// A row, as a query's block gets it. Valid only inside the block.
struct Row { s: Stmt }

// A NULL parameter: sqlite::query(c, sql, sqlite::NO_VALUE).
struct Null {}
let NO_VALUE = Null {};

// A BLOB parameter: sqlite::bytes(data) binds any byte slice (including fixed
// arrays such as u8[32]) as a SQLite BLOB rather than TEXT.
struct Bytes { data: const u8[:] }
fn bytes(data: const u8[:]) -> Bytes { return Bytes { data: data }; }

// A slice of parameters for an IN (...) list: sqlite::list(ids) with
// sqlite::placeholders(ids.len) in the SQL. An empty list gives "" and binds
// nothing, so SQLite runs IN () (false, no rows; NOT IN () is true).
struct List<T> { values: const T[:] }
fn list<T>(values: const T[:]) -> List<T> { return List<T> { values: values }; }

// n "?" placeholders separated by ", ", for an IN (...) list; "" when n <= 0.
fn placeholders(n: i64) -> u8[>..] {
    var out: u8[>..] = [];
    for i in n {
        if i > 0 { out.append(", "); }
        out.push('?');
    }
    return out;
}

// Column i of the row, counting from 0, converted as SQLite converts: int and
// real read NULL as 0, and text a NULL as "". text appends to out, or returns
// the bytes.
fn is_null(r: Row, i: i64) -> bool { column_type_c(r.s.id, i) == NULL }
fn int(r: Row, i: i64) -> i64 { column_int64_c(r.s.id, i) }
fn real(r: Row, i: i64) -> f64 { column_double_c(r.s.id, i) }
fn text(r: Row, i, out: u8[>..]&) { column_text(r.s, i, out); }
fn text(r: Row, i) -> u8[>..] {
    var v: u8[>..] = [];
    column_text(r.s, i, v);
    return v;
}
fn blob(r: Row, i, out: u8[>..]&) { column_blob(r.s, i, out); }

// Runs sql with the parameters given, in order for ?1, ?2, and so on, and
// calls F with each row. Returns the rows' count. A parameter is an integer, a
// real, a bool (1 or 0), bytes (bound as text), bytes(v) (bound as a blob),
// NO_VALUE, or a list(values) whose elements bind in order. Fails with MISUSE
// if the total count differs from the statement's parameter_count.
fn query<F>(c: Conn, sql) -> i64 { run_stmt(c, sql) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1) -> i64 { run_stmt(c, sql, p1) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1, p2) -> i64 { run_stmt(c, sql, p1, p2) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1, p2, p3) -> i64 { run_stmt(c, sql, p1, p2, p3) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1, p2, p3, p4) -> i64 { run_stmt(c, sql, p1, p2, p3, p4) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5) -> i64 { run_stmt(c, sql, p1, p2, p3, p4, p5) { s => rows(s, F) } }
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5, p6) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6) { s => rows(s, F) }
}
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7) { s => rows(s, F) }
}
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8) { s => rows(s, F) }
}
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9) { s => rows(s, F) }
}
fn query<F>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10) { s => rows(s, F) }
}

// Runs sql, as query does, and returns the rows it changed.
fn exec(c: Conn, sql) -> i64 { run_stmt(c, sql) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1) -> i64 { run_stmt(c, sql, p1) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1, p2) -> i64 { run_stmt(c, sql, p1, p2) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1, p2, p3) -> i64 { run_stmt(c, sql, p1, p2, p3) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1, p2, p3, p4) -> i64 { run_stmt(c, sql, p1, p2, p3, p4) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1, p2, p3, p4, p5) -> i64 { run_stmt(c, sql, p1, p2, p3, p4, p5) { s => exec_rows(s) } }
fn exec(c: Conn, sql, p1, p2, p3, p4, p5, p6) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6) { s => exec_rows(s) }
}
fn exec(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7) { s => exec_rows(s) }
}
fn exec(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8) { s => exec_rows(s) }
}
fn exec(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9) { s => exec_rows(s) }
}
fn exec(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10) -> i64 {
    run_stmt(c, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10) { s => exec_rows(s) }
}

fn run_stmt<R>(c: Conn, sql) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, 0);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, param_count(p1));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, param_count(p1) + param_count(p2));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, param_count(p1) + param_count(p2) + param_count(p3));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s, param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5, p6) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s,
                     param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5) +
                     param_count(p6));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    bind_arg(s, i, p6);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s,
                     param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5) +
                     param_count(p6) + param_count(p7));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    bind_arg(s, i, p6);
    bind_arg(s, i, p7);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s,
                     param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5) +
                     param_count(p6) + param_count(p7) + param_count(p8));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    bind_arg(s, i, p6);
    bind_arg(s, i, p7);
    bind_arg(s, i, p8);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s,
                     param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5) +
                     param_count(p6) + param_count(p7) + param_count(p8) + param_count(p9));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    bind_arg(s, i, p6);
    bind_arg(s, i, p7);
    bind_arg(s, i, p8);
    bind_arg(s, i, p9);
    return R(s);
}
fn run_stmt<R>(c: Conn, sql, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10) -> i64 {
    let s, kept = statement(c, sql);
    defer finish(s, kept);
    check_parameters(s,
                     param_count(p1) + param_count(p2) + param_count(p3) + param_count(p4) + param_count(p5) +
                     param_count(p6) + param_count(p7) + param_count(p8) + param_count(p9) + param_count(p10));
    var i: i64 = 1;
    bind_arg(s, i, p1);
    bind_arg(s, i, p2);
    bind_arg(s, i, p3);
    bind_arg(s, i, p4);
    bind_arg(s, i, p5);
    bind_arg(s, i, p6);
    bind_arg(s, i, p7);
    bind_arg(s, i, p8);
    bind_arg(s, i, p9);
    bind_arg(s, i, p10);
    return R(s);
}

// Finalizes c's statements and closes its Db, as close(db) does.
fn close(c: Conn) -> bool {
    cache_clear_c(c.db.id);
    return close(c.db);
}

fn param_count(v: i64) -> i64 { 1 }
fn param_count(v: f64) -> i64 { 1 }
fn param_count(v: bool) -> i64 { 1 }
fn param_count(v: const u8[:]) -> i64 { 1 }
fn param_count(v: Bytes) -> i64 { 1 }
fn param_count(v: Null) -> i64 { 1 }
fn param_count<T>(v: List<T>) -> i64 { v.values.len }

fn check_parameters(s, given: i64) {
    let want = parameter_count(s);
    if given != want {
        fail(MISUSE, str("query: statement has ", want, if want == 1 { " parameter, got " } else { " parameters, got " },
                         given));
    }
}

fn bind(s: Stmt, i, v: i64) { bind_i64(s, i, v); }
fn bind(s: Stmt, i, v: f64) { bind_f64(s, i, v); }
fn bind(s: Stmt, i, v: bool) { bind_i64(s, i, if v { 1 } else { 0 }); }
fn bind(s: Stmt, i, v: const u8[:]) { bind_text(s, i, v); }
fn bind(s: Stmt, i, v: Bytes) { bind_blob(s, i, v.data); }
fn bind(s: Stmt, i, v: Null) { bind_null(s, i); }

fn bind_arg(s, i: i64&, v: i64) { bind(s, i, v); i++; }
fn bind_arg(s, i: i64&, v: f64) { bind(s, i, v); i++; }
fn bind_arg(s, i: i64&, v: bool) { bind(s, i, v); i++; }
fn bind_arg(s, i: i64&, v: const u8[:]) { bind(s, i, v); i++; }
fn bind_arg(s, i: i64&, v: Bytes) { bind(s, i, v); i++; }
fn bind_arg(s, i: i64&, v: Null) { bind(s, i, v); i++; }
fn bind_arg<T>(s, i: i64&, v: List<T>) {
    for x in v.values {
        bind(s, i, x);
        i++;
    }
}

// A statement for sql, ready to bind, and whether c keeps it: c's own, prepared
// now if c has none, or one that isn't kept when c is full or its own is in use.
fn statement(c: Conn, sql) -> Stmt, bool {
    var id: i64 = 0;
    let hit = cache_take_c(c.db.id, sql, id);
    if hit > 0 { return Stmt { id: id }, true; }
    let s = prepare(c.db, sql);
    if hit < 0 { return s, false; }
    return s, cache_put_c(c.db.id, sql, s.id);
}

// Ends a query's use of its statement, on every way out of the query, a bind
// that fails included: one the Conn keeps is ready for the next query.
fn finish(s: Stmt, kept: bool) {
    if kept {
        cache_release_c(s.id);
    } else {
        finalize_c(s.id);
    }
}

// Steps s to its end, calling F with each row.
fn rows<F>(s: Stmt) -> i64 {
    var n = 0;
    while step(s) {
        F(Row { s: s });
        n++;
    }
    return n;
}

// Steps s to completion and returns its connection's change count, captured
// under the connection mutex.
fn exec_rows(s) -> i64 {
    var n: i64 = 0;
    let rc = exec_stmt_c(s.id, n);
    if rc != DONE { check_stmt(s, rc); }
    return n;
}
