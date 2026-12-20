// A return out of a transaction's block rolls the transaction back: its rows
// are gone, the connection is out of it, and the next transaction commits.
// Nested, it undoes the savepoint of each block the return leaves, and an
// outer transaction that the return stays inside goes on.
import std;
import sqlite from "../../";
import check from "../";

// Adds n, then returns out of the block.
fn add_and_return(db: sqlite::Db, n: i64) -> bool {
    let errs = sqlite::transaction(db) {
        sqlite::exec(db, str("INSERT INTO t VALUES (", n, ")"));
        return true;
    };
    return errs.len > 0;
}

// Adds n and n + 1 in a transaction and one inside it, then returns out of
// both.
fn add_and_return_twice(db: sqlite::Db, n: i64) -> bool {
    let errs = sqlite::transaction(db) {
        sqlite::exec(db, str("INSERT INTO t VALUES (", n, ")"));
        let inner = sqlite::transaction(db) {
            sqlite::exec(db, str("INSERT INTO t VALUES (", n + 1, ")"));
            return true;
        };
    };
    return errs.len > 0;
}

// The rows of t, in order, as "1 2 3 ".
fn rows(db: sqlite::Db) -> u8[>..] {
    let s = sqlite::prepare(db, "SELECT n FROM t ORDER BY n");
    var ns: u8[>..] = [];
    while sqlite::step(s) { format(ns, sqlite::column_i64(s, 0), " "); }
    sqlite::finalize(s);
    return ns;
}

fn main() {
    let path = check::temp_db("return_out");
    let failed = sqlite::run() {
        let db = sqlite::open(path);
        let other = sqlite::open(path);
        sqlite::exec(db, "CREATE TABLE t (n INTEGER)");

        check::that("returned out", add_and_return(db, 1));
        check::that("out of the transaction", !sqlite::in_transaction(db));
        check::text("1 rolled back", rows(db), "");
        check::errors("the next transaction", sqlite::transaction(db) {
            sqlite::exec(db, "INSERT INTO t VALUES (2)");
        });
        check::that("out of it too", !sqlite::in_transaction(db));
        check::text("another connection sees 2", rows(other), "2 ");

        check::errors("a return out of an inner transaction", sqlite::transaction(db) {
            sqlite::exec(db, "INSERT INTO t VALUES (3)");
            check::that("returned out", add_and_return(db, 4));
            check::that("the outer one goes on", sqlite::in_transaction(db));
            sqlite::exec(db, "INSERT INTO t VALUES (5)");
        });
        check::text("only 4 undone", rows(other), "2 3 5 ");

        check::that("returned out of two", add_and_return_twice(db, 6));
        check::that("out of both", !sqlite::in_transaction(db));
        check::text("6 and 7 rolled back", rows(db), "2 3 5 ");

        check::that("closed", sqlite::close(db));
        check::that("other closed", sqlite::close(other));
    };
    check::errors("run", failed);
    check::remove_db(path);
}
