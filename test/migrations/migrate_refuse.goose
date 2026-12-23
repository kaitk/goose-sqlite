// The migrator refuses, and applies nothing, when a recorded migration changed
// or is gone, when the list is out of order, two names share a time, or a
// name has no real time, and when it is called inside a transaction.
import std;
import sqlite from "../../";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.10";
import check from "../";

let FIRST = sqlite::Migration { name: "20260101000000_first", sql: "CREATE TABLE a (x)" };
let SECOND = sqlite::Migration { name: "20260102000000_second", sql: "CREATE TABLE b (y)" };
let THIRD = sqlite::Migration { name: "20260103000000_third", sql: "CREATE TABLE c (z)" };

let EDITED = [
    sqlite::Migration { name: "20260101000000_first", sql: "CREATE TABLE a (x, w)" },
    SECOND,
    THIRD,
];

fn tables(db: sqlite::Db) -> i64 {
    let s = sqlite::prepare(db, "SELECT count(*) FROM sqlite_master WHERE type = 'table'");
    sqlite::step(s);
    let n = sqlite::column_i64(s, 0);
    sqlite::finalize(s);
    return n;
}

fn main() {
    let path = check::temp_db("migrate_refuse");
    check::errors("refusals", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [FIRST, SECOND]), 2);
        check::errors("the first, edited", sqlite::run() { sqlite::migrate(db, EDITED); });
        check::errors("the second, gone", sqlite::run() { sqlite::migrate(db, [FIRST, THIRD]); });
        check::errors("out of order", sqlite::run() { sqlite::migrate(db, [FIRST, THIRD, SECOND]); });
        check::errors("twice", sqlite::run() { sqlite::migrate(db, [FIRST, SECOND, SECOND]); });
        check::errors("the same time", sqlite::run() {
            sqlite::migrate(db, [
                FIRST,
                SECOND,
                sqlite::Migration { name: "20260103000000_add1", sql: "" },
                sqlite::Migration { name: "20260103000000_add_2", sql: "" },
            ]);
        });
        check::errors("no time", sqlite::run() {
            sqlite::migrate(db, [FIRST, SECOND, sqlite::Migration { name: "2026_third", sql: "" }]);
        });
        for name in ["20260231000000_x", "20250229000000_x", "21000229000000_x", "20261301000000_x",
                     "20260100000000_x", "20260431000000_x", "20260301240000_x", "20260301006000_x",
                     "20260301000060_x"] {
            check::errors(name, sqlite::run() {
                sqlite::migrate(db, [FIRST, SECOND, sqlite::Migration { name: name, sql: "" }]);
            });
        }
        // Fails at the last name only, so the leap days passed.
        check::errors("leap days", sqlite::run() {
            sqlite::migrate(db, [
                sqlite::Migration { name: "20000229235959_x", sql: "" },
                sqlite::Migration { name: "20280229000000_x", sql: "" },
                sqlite::Migration { name: "2029_x", sql: "" },
            ]);
        });
        check::errors("in a transaction", sqlite::transaction(db) {
            sqlite::migrate(db, [FIRST, SECOND, THIRD]);
        });
        check::eq("tables: a, b, and the record", tables(db), 3);
        check::eq("the third, applied", sqlite::migrate(db, [FIRST, SECOND, THIRD]), 1);
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
}
