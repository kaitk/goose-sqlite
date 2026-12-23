// The migrator applies the migrations in order, each file whole, with its
// breakpoint lines as comments, records each with drizzle-orm's hash and
// times, skips the recorded ones on the next start, and leaves foreign_keys
// as it found it.
import std;
import sqlite from "../../";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.10";
import check from "../";

let MIGRATIONS = [
    sqlite::Migration {
        name: "20260101000000_projects",
        sql:  embed_file("files/20260101000000_projects/migration.sql"),
    },
    sqlite::Migration {
        name: "20260102093000_entries",
        sql:  embed_file("files/20260102093000_entries/migration.sql"),
    },
];

let MORE = [
    MIGRATIONS[0],
    MIGRATIONS[1],
    sqlite::Migration { name: "20260103000000_notes", sql: "ALTER TABLE project ADD COLUMN note text" },
];

fn int(db: sqlite::Db, sql) -> i64 {
    let s = sqlite::prepare(db, sql);
    sqlite::step(s);
    let n = sqlite::column_i64(s, 0);
    sqlite::finalize(s);
    return n;
}

fn main() {
    let path = check::temp_db("migrate");
    check::errors("a new database", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, MIGRATIONS), 2);
        let s = sqlite::prepare(db, "SELECT name, hash, created_at, length(applied_at) FROM __drizzle_migrations ORDER BY id");
        while sqlite::step(s) {
            var name: u8[>..] = [];
            var sum:  u8[>..] = [];
            sqlite::column_text(s, 0, name);
            sqlite::column_text(s, 1, sum);
            print(name, " ", sum, " ", sqlite::column_i64(s, 2), " ", sqlite::column_i64(s, 3));
        }
        sqlite::finalize(s);
        check::eq("projects, inserted by the second", int(db, "SELECT count(*) FROM project"), 1);
        check::eq("indexes", int(db, "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND name IN ('entry_project_idx', 'project_name_unique')"), 2);
        var schema: u8[>..] = [];
        let t = sqlite::prepare(db, "SELECT sql FROM sqlite_master WHERE name = '__drizzle_migrations'");
        sqlite::step(t);
        sqlite::column_text(t, 0, schema);
        sqlite::finalize(t);
        check::text("the table, as drizzle-orm creates it", schema, "CREATE TABLE \"__drizzle_migrations\" (\n\t\t\tid INTEGER PRIMARY KEY,\n\t\t\thash text NOT NULL,\n\t\t\tcreated_at numeric,\n\t\t\tname text,\n\t\t\tapplied_at TEXT\n\t\t)");
        check::eq("foreign_keys after", int(db, "PRAGMA foreign_keys"), 1);
        check::that("closed", sqlite::close(db));
    });
    check::errors("the next start", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, MIGRATIONS), 0);
        check::eq("with one more, applied", sqlite::migrate(db, MORE), 1);
        check::eq("recorded", int(db, "SELECT count(*) FROM __drizzle_migrations"), 3);
        check::that("closed", sqlite::close(db));
    });
    check::errors("foreign keys off", sqlite::run() {
        let db = sqlite::open(path, sqlite::READ_WRITE, false);
        check::eq("applied", sqlite::migrate(db, MORE), 0);
        check::eq("foreign_keys after", int(db, "PRAGMA foreign_keys"), 0);
        check::that("closed", sqlite::close(db));
    });
    check::text("applied_at", sqlite::iso_time(1790249490123), "2026-09-24T11:31:30.123Z");
    check::text("applied_at before 1970", sqlite::iso_time(-86400000), "1969-12-31T00:00:00.000Z");
    check::remove_db(path);
}
