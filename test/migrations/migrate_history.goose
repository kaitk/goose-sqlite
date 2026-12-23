// The migrator refuses a history that isn't the list's first migrations, each
// once: a gap, rows in reverse, a row recorded twice, and a row with no
// name. A failure finalizes the statements it prepared, so the connection
// still closes.
import std;
import sqlite from "../../";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.10";
import check from "../";

let A = sqlite::Migration { name: "20260101000000_a", sql: "CREATE TABLE a (x)" };
let B = sqlite::Migration { name: "20260102000000_b", sql: "CREATE TABLE b (y)" };
let C = sqlite::Migration { name: "20260103000000_c", sql: "CREATE TABLE c (z)" };

fn int(db: sqlite::Db, sql) -> i64 {
    let s = sqlite::prepare(db, sql);
    sqlite::step(s);
    let n = sqlite::column_i64(s, 0);
    sqlite::finalize(s);
    return n;
}

fn main() {
    let path = check::temp_db("migrate_history");
    check::errors("a gap", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [A, C]), 2);
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [A, B, C]); });
        check::eq("tables", int(db, "SELECT count(*) FROM sqlite_master WHERE type = 'table'"), 3);
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("recorded in reverse", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [A, B]), 2);
        sqlite::exec(db, "UPDATE __drizzle_migrations SET id = id + 10 WHERE name = '20260101000000_a'");
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [A, B, C]); });
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("recorded twice", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [A]), 1);
        sqlite::exec(db, "INSERT INTO __drizzle_migrations (hash, created_at, name) SELECT hash, created_at, name FROM __drizzle_migrations");
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [A, B]); });
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("no name", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [A]), 1);
        sqlite::exec(db, "INSERT INTO __drizzle_migrations (hash, created_at) VALUES ('0', 0)");
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [A, B]); });
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("a history table with no applied_at", sqlite::run() {
        let db = sqlite::open(path);
        sqlite::exec(db, "CREATE TABLE __drizzle_migrations (id INTEGER PRIMARY KEY, hash text NOT NULL, created_at numeric, name text)");
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [A]); });
        check::that("not in a transaction", !sqlite::in_transaction(db));
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
}
