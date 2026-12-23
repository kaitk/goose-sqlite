// The migrator: a program's SQL files, compiled in, applied once each in
// order, and recorded with their SHA-256 in __drizzle_migrations, as
// drizzle-orm's SQLite migrator records them, so a database migrated by
// either opens in the other (docs/architecture.md, "Migrations").
//
//   import sqlite.migrate;
//   let MIGRATIONS = [
//       sqlite::Migration { name: "20260101000000_init",
//                           sql: embed_file("migrations/20260101000000_init/migration.sql") },
//   ];
//   sqlite::busy_timeout(db, 5000);
//   let applied = sqlite::migrate(db, MIGRATIONS);    // inside sqlite::run
//
// Its own module, so a program that doesn't migrate needs no goose-hash.
namespace sqlite;

import std;
import os;
import .sqlite;
import hash from "github.com/kaitk/goose-hash@v0.0.10";

// One migration: its folder's name, which starts with its yyyyMMddHHmmss
// time in UTC, and its migration.sql, which runs whole: each statement ends
// in `;`, and SQLite reads drizzle-kit's `--> statement-breakpoint` lines as
// comments. It must not control the transaction (BEGIN, COMMIT, END,
// ROLLBACK), VACUUM, or change journal_mode.
struct Migration { name: const u8[:], sql: const u8[:] }

// Applies the migrations db hasn't recorded, in the order given, which must
// be by name, each with a time of its own, and returns how many it applied.
// All of them run in one immediate transaction, with foreign keys off, and a
// foreign_key_check before COMMIT; any failure rolls back every one, and
// when the ROLLBACK itself fails, the error says so. Fails, and applies none,
// unless the recorded migrations are the list's first ones, unchanged: a
// mistake is fixed by a new migration, never by editing one. Restores
// foreign_keys as it found it. Runs outside a transaction, since SQLite
// ignores foreign_keys inside one. Set a busy_timeout on db first, or a
// program that starts while another migrates fails with BUSY at once.
fn migrate(db: Db, migrations) -> i64 {
    if in_transaction(db) { fail(MISUSE, "migrate: inside a transaction"); }
    var last: const u8[:] = "";
    for m in migrations {
        folder_millis(m.name);
        if compare(m.name, last) <= 0 { fail(str("migrate: ", m.name, " is out of order, after ", last)); }
        // drizzle-orm sorts by localeCompare, which agrees with this order
        // only where the times differ.
        if last.len > 0 && m.name[..14] == last[..14] {
            fail(str("migrate: ", m.name, " has the same time as ", last));
        }
        last = m.name;
    }
    let foreign_keys = first_i64(db, "PRAGMA foreign_keys") != 0;
    exec(db, "PRAGMA foreign_keys = OFF");
    var applied = 0;
    let failed = run() {
        exec(db, "BEGIN IMMEDIATE");
        let failed_apply = run() { applied = apply_migrations(db, migrations); };
        for e in failed_apply { fail(e.code, str(e.message, rolled_back(db))); }
        let rc = exec_c(db.id, "COMMIT");
        if rc != OK {
            var msg: u8[>..] = [];
            message(db.id, rc, msg);
            fail(rc, str(msg, rolled_back(db)));
        }
    };
    var restore_rc = OK;
    var restore_msg: u8[>..] = [];
    if foreign_keys && in_transaction(db) {
        // After a failed ROLLBACK: SQLite ignores foreign_keys inside a
        // transaction.
        restore_rc = ERROR;
        format(restore_msg, "the connection is still in the transaction, so foreign keys stay off");
    } else if !in_transaction(db) {
        // Also when it was off: a file that committed may have turned it on.
        restore_rc = exec_c(db.id, if foreign_keys { "PRAGMA foreign_keys = ON" } else { "PRAGMA foreign_keys = OFF" });
        if restore_rc != OK { message(db.id, restore_rc, restore_msg); }
    }
    for e in failed {
        if restore_rc != OK { fail(e.code, str(e.message, "; restoring foreign_keys then failed: ", restore_msg)); }
        fail(e.code, e.message);
    }
    if restore_rc != OK { fail(restore_rc, str("migrate: restoring foreign_keys: ", restore_msg)); }
    return applied;
}

// Rolls back db's transaction, unless SQLite has already, and returns what to
// append to the error that caused it: nothing, or why the rollback failed.
fn rolled_back(db: Db) -> u8[>..] {
    var out: u8[>..] = [];
    if autocommit_c(db.id) { return out; }
    let rc = exec_c(db.id, "ROLLBACK");
    if rc != OK {
        format(out, "; ROLLBACK then failed: ");
        message(db.id, rc, out);
        if !autocommit_c(db.id) { format(out, "; the connection is still in the transaction"); }
    }
    return out;
}

// The first column of sql's first row.
fn first_i64(db: Db, sql) -> i64 {
    let s = prepare(db, sql);
    defer finalize(s);
    step(s);
    return column_i64(s, 0);
}

fn apply_migrations(db: Db, migrations) -> i64 {
    if first_i64(db, "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = '__drizzle_migrations'") > 0 {
        if first_i64(db, "SELECT count(*) FROM pragma_table_info('__drizzle_migrations') WHERE name = 'name'") == 0 {
            fail("migrate: __drizzle_migrations predates drizzle-kit's named migrations");
        }
    } else {
        // drizzle-orm's text, whitespace included, so either program leaves
        // the same schema: 1.0.0-rc.4's libsql migrator's. Its other
        // drivers indent by a tab more.
        exec(db, "CREATE TABLE \"__drizzle_migrations\" (\n\t\t\tid INTEGER PRIMARY KEY,\n\t\t\thash text NOT NULL,\n\t\t\tcreated_at numeric,\n\t\t\tname text,\n\t\t\tapplied_at TEXT\n\t\t)");
    }
    let recorded = check_recorded(db, migrations);

    var applied = 0;
    let record = prepare(db, "INSERT INTO __drizzle_migrations (hash, created_at, name, applied_at) VALUES (?, ?, ?, ?)");
    defer finalize(record);
    for m in migrations[recorded..] {
        let failed = run() {
            // A COMMIT, END, or ROLLBACK in the file ends the savepoint with
            // the transaction, so RELEASE fails, even after a new BEGIN.
            exec(db, "SAVEPOINT goose_sqlite_migration");
            exec(db, m.sql);
            let rc = exec_c(db.id, "RELEASE goose_sqlite_migration");
            if rc != OK {
                var msg: u8[>..] = [];
                format(msg, "ended migrate's transaction, so what ran before it may be committed: a migration must not BEGIN, COMMIT, END, or ROLLBACK (");
                message(db.id, rc, msg);
                format(msg, ")");
                // Only "no such savepoint" means the file ended it.
                fail(if rc == ERROR { MISUSE } else { rc }, msg);
            }
            bind_text(record, 1, hex_sha256(m.sql));
            bind_i64(record, 2, folder_millis(m.name));
            bind_text(record, 3, m.name);
            bind_text(record, 4, iso_time(time_ns() / 1000000));
            while step(record) {}
            reset(record);
        };
        for e in failed { fail(e.code, str(m.name, ": ", e.message)); }
        applied++;
    }
    // Only when something ran, so rows that broke a key before can't stop a
    // start that changes nothing.
    if applied > 0 {
        let check = prepare(db, "PRAGMA foreign_key_check");
        defer finalize(check);
        if step(check) {
            var violation: u8[>..] = [];
            format(violation, "migrate: foreign_key_check: a row of ");
            column_text(check, 0, violation);
            format(violation, " refers to a missing row of ");
            column_text(check, 2, violation);
            fail(CONSTRAINT, violation);
        }
    }
    return applied;
}

// Checks that the recorded rows, by id, are the list's first migrations, in
// its order, each once and unchanged, and returns how many there are. drizzle
// names every row: it fills in the names of rows from before its named
// migrations when it adds the column.
fn check_recorded(db: Db, migrations) -> i64 {
    var problems: u8[>..]   = [];
    var seen:     bool[>..] = [];
    for m in migrations { seen.push(false); }
    var recorded = 0;
    let rows = prepare(db, "SELECT id, name, hash FROM __drizzle_migrations ORDER BY id");
    defer finalize(rows);
    while step(rows) {
        if is_null(rows, 1) {
            format(problems, "\n  the row of id ", column_i64(rows, 0), ": no name");
            continue;
        }
        var name: u8[>..] = [];
        var sum:  u8[>..] = [];
        column_text(rows, 1, name);
        column_text(rows, 2, sum);
        var at = -1;
        for m, i in migrations {
            if m.name == name { at = i; }
        }
        if at < 0 {
            format(problems, "\n  ", name, ": applied, but no longer among the migrations");
        } else if seen[at] {
            format(problems, "\n  ", name, ": recorded twice");
        } else {
            seen[at] = true;
            if hex_sha256(migrations[at].sql) != sum {
                format(problems, "\n  ", name, ": edited after it was applied; restore it, and add a new migration instead");
            }
            if at < recorded {
                format(problems, "\n  ", name, ": applied after a later migration");
            } else {
                recorded = at + 1;
            }
        }
    }
    for i in recorded {
        if !seen[i] { format(problems, "\n  ", migrations[i].name, ": not applied, but a later migration was"); }
    }
    if problems.len > 0 { fail(str("migrate: the recorded migrations don't match the list:", problems)); }
    return recorded;
}

fn hex_sha256(text: const u8[:]) -> u8[>..] {
    let digest = hash::sha256(text);
    var out: u8[>..] = [];
    let digits = "0123456789abcdef";
    for b in digest {
        out.push(digits[(b >> 4) as i64]);
        out.push(digits[(b & 15) as i64]);
    }
    return out;
}

// drizzle-orm's created_at: the name's leading yyyyMMddHHmmss as
// milliseconds since 1970, in UTC. Fails unless it is a real time.
fn folder_millis(name) -> i64 {
    if name.len < 14 { fail(str("migrate: ", name, " doesn't start with yyyyMMddHHmmss")); }
    for c in name[..14] {
        if c < '0' || c > '9' { fail(str("migrate: ", name, " doesn't start with yyyyMMddHHmmss")); }
    }
    fn part(from: i64, to: i64) -> i64 {
        var n = 0;
        for c in name[from..to] { n = n * 10 + (c - '0') as i64; }
        return n;
    }
    let year = part(0, 4);
    let month = part(4, 6);
    let day = part(6, 8);
    let hour = part(8, 10);
    let minute = part(10, 12);
    let second = part(12, 14);
    if month < 1 || month > 12 || day < 1 || day > days_in_month(year, month) || hour > 23 || minute > 59 || second > 59 {
        fail(str("migrate: ", name, " doesn't start with a real yyyyMMddHHmmss time"));
    }
    return days_from_civil(year, month, day) * 86400000 + hour * 3600000 + minute * 60000 + second * 1000;
}

fn days_in_month(year: i64, month: i64) -> i64 {
    if month == 2 { return if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) { 29 } else { 28 }; }
    if month == 4 || month == 6 || month == 9 || month == 11 { return 30; }
    return 31;
}

// The days from 1970-01-01 to a date of the proleptic Gregorian calendar,
// and back: Howard Hinnant's algorithms (chrono-Compatible Low-Level Date
// Algorithms).
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = (if y >= 0 { y } else { y - 399 }) / 400;
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468;
}

// JavaScript's toISOString for ms since 1970, which drizzle-orm records as
// applied_at: 2026-12-19T08:30:00.000Z.
fn iso_time(ms: i64) -> u8[>..] {
    let day_ms = 86400000;
    var t = ms % day_ms;
    if t < 0 { t += day_ms; }
    let z = (ms - t) / day_ms + 719468;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + (if month <= 2 { 1 } else { 0 });
    var out: u8[>..] = [];
    zero_padded(out, year, 4);
    out.push('-');
    zero_padded(out, month, 2);
    out.push('-');
    zero_padded(out, day, 2);
    out.push('T');
    zero_padded(out, t / 3600000, 2);
    out.push(':');
    zero_padded(out, t / 60000 % 60, 2);
    out.push(':');
    zero_padded(out, t / 1000 % 60, 2);
    out.push('.');
    zero_padded(out, t % 1000, 3);
    out.push('Z');
    return out;
}

fn zero_padded(out: u8[>..]&, n: i64, width: i64) {
    var d = 1;
    for i in width - 1 { d *= 10; }
    while d > n && d > 1 {
        out.push('0');
        d /= 10;
    }
    format(out, n);
}
