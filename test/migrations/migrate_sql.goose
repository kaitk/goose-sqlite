// The migrator runs each file whole, as SQLite reads it: a breakpoint marker
// in a comment or in a string literal is only text. A file that ends the
// transaction, even one that begins another, fails the run, which leaves the
// connection outside one, with foreign_keys back on.
import std;
import sqlite from "../../";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.6";
import check from "../";

let COMMENTED = sqlite::Migration {
    name: "20260101000000_commented",
    sql:  "CREATE TABLE t (x);\n-- x --> statement-breakpoint DROP TABLE t;\n",
};
let QUOTED = sqlite::Migration {
    name: "20260102000000_quoted",
    sql:  "CREATE TABLE s (v TEXT);\nINSERT INTO s VALUES ('a;\n--> statement-breakpoint\nb');\n",
};
let COMMITS = sqlite::Migration { name: "20260103000000_commits", sql: "CREATE TABLE c (x);\nCOMMIT;\n" };
let ROLLS_BACK = sqlite::Migration { name: "20260103000000_rolls_back", sql: "CREATE TABLE r (x);\nROLLBACK;\n" };
let BEGINS_AGAIN = sqlite::Migration {
    name: "20260103000000_begins_again",
    sql:  "CREATE TABLE b (x);\nROLLBACK;\nBEGIN;\n",
};

fn int(db: sqlite::Db, sql) -> i64 {
    let s = sqlite::prepare(db, sql);
    sqlite::step(s);
    let n = sqlite::column_i64(s, 0);
    sqlite::finalize(s);
    return n;
}

fn main() {
    let path = check::temp_db("migrate_sql");
    check::errors("markers as text", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [COMMENTED, QUOTED]), 2);
        check::eq("t, kept", int(db, "SELECT count(*) FROM sqlite_master WHERE name = 't'"), 1);
        let s = sqlite::prepare(db, "SELECT v FROM s");
        sqlite::step(s);
        var v: u8[>..] = [];
        sqlite::column_text(s, 0, v);
        sqlite::finalize(s);
        check::text("the literal", v, "a;\n--> statement-breakpoint\nb");
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("a COMMIT in a file", sqlite::run() {
        let db = sqlite::open(path);
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [COMMENTED, COMMITS]); });
        check::that("not in a transaction", !sqlite::in_transaction(db));
        check::eq("foreign_keys after", int(db, "PRAGMA foreign_keys"), 1);
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("a ROLLBACK in a file", sqlite::run() {
        let db = sqlite::open(path);
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [COMMENTED, ROLLS_BACK]); });
        check::that("not in a transaction", !sqlite::in_transaction(db));
        check::eq("tables", int(db, "SELECT count(*) FROM sqlite_master"), 0);
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("a ROLLBACK and BEGIN in a file", sqlite::run() {
        let db = sqlite::open(path);
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [COMMENTED, BEGINS_AGAIN]); });
        check::that("not in a transaction", !sqlite::in_transaction(db));
        check::eq("tables", int(db, "SELECT count(*) FROM sqlite_master"), 0);
        check::eq("applied first", sqlite::migrate(db, [COMMENTED]), 1);
        check::errors("migrate after", sqlite::run() { sqlite::migrate(db, [COMMENTED, BEGINS_AGAIN]); });
        check::that("not in a transaction after", !sqlite::in_transaction(db));
        check::eq("recorded", int(db, "SELECT count(*) FROM __drizzle_migrations"), 1);
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
}
