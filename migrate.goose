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
//   let applied = sqlite::migrate(db, MIGRATIONS);    // inside sqlite::run
//
// Its own module, so a program that doesn't migrate needs no goose-hash.
namespace sqlite;

import std;
import os;
import .sqlite;
import hash from "github.com/kaitk/goose-hash@v0.0.6";

// One migration: its folder's name, which starts with its yyyyMMddHHmmss
// time in UTC, and its migration.sql, whose statements
// `--> statement-breakpoint` lines may separate.
struct Migration { name: const u8[:], sql: const u8[:] }

let BREAKPOINT = "--> statement-breakpoint";

// Applies the migrations db hasn't recorded, in the order given, which must
// be by name, and returns how many it applied. All of them run in one
// immediate transaction, with foreign keys off, and a foreign_key_check
// before COMMIT; any failure rolls back every one. Fails, and applies none,
// when a recorded migration is missing from the list or its SQL changed
// since: a mistake is fixed by a new migration, never by editing one.
// Restores foreign_keys as it found it. Runs outside a transaction, since
// SQLite ignores foreign_keys inside one.
fn migrate(db: Db, migrations) -> i64 {
    if in_transaction(db) { fail(MISUSE, "migrate: inside a transaction"); }
    var last: const u8[:] = "";
    for m in migrations {
        folder_millis(m.name);
        if compare(m.name, last) <= 0 { fail(str("migrate: ", m.name, " is out of order, after ", last)); }
        last = m.name;
    }
    let s = prepare(db, "PRAGMA foreign_keys");
    step(s);
    let foreign_keys = column_i64(s, 0) != 0;
    finalize(s);
    exec(db, "PRAGMA foreign_keys = OFF");
    var applied = 0;
    let failed = run() {
        exec(db, "BEGIN IMMEDIATE");
        let failed_apply = run() { applied = apply_migrations(db, migrations); };
        for e in failed_apply {
            rollback(db, false);
            fail(e.code, e.message);
        }
        let rc = exec_c(db.id, "COMMIT");
        if rc != OK {
            var msg: u8[>..] = [];
            message(db.id, rc, msg);
            rollback(db, false);
            fail(rc, msg);
        }
    };
    if foreign_keys { exec_c(db.id, "PRAGMA foreign_keys = ON"); }
    for e in failed { fail(e.code, e.message); }
    return applied;
}

fn apply_migrations(db: Db, migrations) -> i64 {
    let table = prepare(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '__drizzle_migrations'");
    let exists = step(table);
    finalize(table);
    if exists {
        let named = prepare(db, "SELECT count(*) FROM pragma_table_info('__drizzle_migrations') WHERE name = 'name'");
        step(named);
        let has_name = column_i64(named, 0) > 0;
        finalize(named);
        if !has_name { fail("migrate: __drizzle_migrations predates drizzle-kit's named migrations"); }
    } else {
        // drizzle-orm's text, whitespace included, so either program leaves
        // the same schema.
        exec(db, "CREATE TABLE \"__drizzle_migrations\" (\n\t\t\tid INTEGER PRIMARY KEY,\n\t\t\thash text NOT NULL,\n\t\t\tcreated_at numeric,\n\t\t\tname text,\n\t\t\tapplied_at TEXT\n\t\t)");
    }

    var problems: u8[>..] = [];
    let recorded = prepare(db, "SELECT name, hash FROM __drizzle_migrations WHERE name IS NOT NULL ORDER BY id");
    let failed_read = run() {
        while step(recorded) {
            var name: u8[>..] = [];
            var sum:  u8[>..] = [];
            column_text(recorded, 0, name);
            column_text(recorded, 1, sum);
            var found = false;
            for m in migrations {
                if m.name == name {
                    found = true;
                    if hex_sha256(m.sql) != sum { format(problems, "\n  ", name, ": edited after it was applied"); }
                }
            }
            if !found { format(problems, "\n  ", name, ": applied, but no longer among the migrations"); }
        }
    };
    finalize(recorded);
    for e in failed_read { fail(e.code, e.message); }
    if problems.len > 0 {
        fail(str("migrate: applied migrations changed; restore them and add a new one instead:", problems));
    }

    let ran = prepare(db, "SELECT 1 FROM __drizzle_migrations WHERE name = ?");
    let record = prepare(db, "INSERT INTO __drizzle_migrations (hash, created_at, name, applied_at) VALUES (?, ?, ?, ?)");
    var applied = 0;
    let failed_apply = run() {
        for m in migrations {
            bind_text(ran, 1, m.name);
            let done = step(ran);
            reset(ran);
            if !done {
                let failed_sql = run() {
                    var rest = m.sql;
                    while rest.len > 0 {
                        let at = find(rest, BREAKPOINT);
                        if at < 0 {
                            exec(db, rest);
                            rest = rest[rest.len..];
                        } else {
                            exec(db, rest[..at]);
                            rest = rest[at + BREAKPOINT.len..];
                        }
                    }
                };
                for e in failed_sql { fail(e.code, str(m.name, ": ", e.message)); }
                bind_text(record, 1, hex_sha256(m.sql));
                bind_i64(record, 2, folder_millis(m.name));
                bind_text(record, 3, m.name);
                bind_text(record, 4, iso_time(time_ns() / 1000000));
                while step(record) {}
                reset(record);
                applied++;
            }
        }
        // Only when something ran, so rows that broke a key before can't
        // stop a start that changes nothing.
        if applied > 0 {
            let check = prepare(db, "PRAGMA foreign_key_check");
            var violation: u8[>..] = [];
            if step(check) {
                format(violation, "migrate: foreign_key_check: a row of ");
                column_text(check, 0, violation);
                format(violation, " refers to a missing row of ");
                column_text(check, 2, violation);
            }
            finalize(check);
            if violation.len > 0 { fail(CONSTRAINT, violation); }
        }
    };
    finalize(ran);
    finalize(record);
    for e in failed_apply { fail(e.code, e.message); }
    return applied;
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
// milliseconds since 1970, in UTC.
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
    let days = days_from_civil(part(0, 4), part(4, 6), part(6, 8));
    return days * 86400000 + part(8, 10) * 3600000 + part(10, 12) * 60000 + part(12, 14) * 1000;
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
