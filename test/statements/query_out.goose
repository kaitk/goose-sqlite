// A block that leaves a query at its first row, by return, by a return from a
// catcher of the program's own, or by fail, and a query whose bind fails: the
// query's statement is finished on the way out, so later transactions commit,
// the next query finds no old bindings, and one the Conn didn't keep is
// finalized, so the Conn closes.
import std;
import sqlite from "../../";
import check from "../";

let INSERT = "INSERT INTO t (n) VALUES (?), (? + 1) RETURNING n";

// The first n that the INSERT returns.
fn insert_first(c: sqlite::Conn&, n: i64) -> i64 {
    sqlite::query(c, INSERT, n, n) { r => return sqlite::int(r, 0); };
    return -1;
}

// The same, in a transaction, which the return rolls back.
fn insert_first_in_transaction(c: sqlite::Conn&, n: i64) -> i64 {
    let errs = sqlite::transaction(c.db) {
        sqlite::query(c, INSERT, n, n) { r => return sqlite::int(r, 0); };
    };
    return -1;
}

// A catcher of the program's own, such as a route's.
fn caught<F>() -> i64 {
    F();
    return -1;
}

// The rows of t, in order, as "1 2 3 ".
fn rows(c: sqlite::Conn&) -> u8[>..] {
    var ns: u8[>..] = [];
    sqlite::query(c, "SELECT n FROM t ORDER BY n") { r => format(ns, sqlite::int(r, 0), " "); };
    return ns;
}

// A transaction that inserts n, through SQL of its own, and commits.
fn next(c: sqlite::Conn&, n: i64) {
    check::errors("the next transaction", sqlite::transaction(c.db) {
        sqlite::exec(c.db, str("INSERT INTO t VALUES (", n, ")"));
    });
    check::that("not in a transaction", !sqlite::in_transaction(c.db));
}

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (n INTEGER UNIQUE)");

        print("== return");
        check::eq("returned", insert_first(c, 10), 10);
        next(c, 1);
        check::text("10 and 11 kept", rows(c), "1 10 11 ");

        print("== return out of a transaction too");
        check::eq("returned", insert_first_in_transaction(c, 20), 20);
        next(c, 2);
        check::text("20 and 21 rolled back", rows(c), "1 2 10 11 ");

        print("== return out of an inner transaction");
        check::errors("outer", sqlite::transaction(c.db) {
            sqlite::exec(c.db, "INSERT INTO t VALUES (3)");
            check::eq("returned", insert_first_in_transaction(c, 30), 30);
            sqlite::exec(c.db, "INSERT INTO t VALUES (4)");
        });
        check::text("30 and 31 rolled back", rows(c), "1 2 3 4 10 11 ");

        print("== return from the program's catcher");
        let got = caught() {
            let errs = sqlite::transaction(c.db) {
                sqlite::query(c, INSERT, 40, 40) { r => return sqlite::int(r, 0) from caught; };
            };
        };
        check::eq("caught", got, 40);
        next(c, 5);
        check::text("40 and 41 rolled back", rows(c), "1 2 3 4 5 10 11 ");

        print("== fail");
        check::errors("the block fails", sqlite::transaction(c.db) {
            sqlite::query(c, INSERT, 50, 50) { r => sqlite::fail("not 50"); };
        });
        check::errors("the query fails", sqlite::transaction(c.db) {
            sqlite::query(c, INSERT, 4, 4) { r => check::that("no row", false); };
        });
        next(c, 6);
        check::text("nothing else inserted", rows(c), "1 2 3 4 5 6 10 11 ");

        print("== a parameter count that differs");
        check::errors("two values for one parameter", sqlite::run() {
            sqlite::query(c, "SELECT ?", 1, 2) { r => check::that("no row", false); };
        });
        check::errors("no value for one parameter", sqlite::run() {
            sqlite::query(c, "SELECT ?") { r => check::that("no row", false); };
        });
        sqlite::query(c, "SELECT ?", 99) { r => check::eq("the statement still works", sqlite::int(r, 0), 99); };

        print("== a statement the Conn doesn't keep");
        while sqlite::statements(c) < sqlite::STATEMENTS {
            sqlite::query(c, str("SELECT ", sqlite::statements(c))) { r => };
        }
        check::errors("two values for one parameter", sqlite::run() {
            sqlite::query(c, "SELECT ? + 1", 1, 2) { r => check::that("no row", false); };
        });
        fn first_of(n: i64) -> i64 {
            sqlite::query(c, "INSERT INTO t VALUES (?) RETURNING n + 0", n) { r => return sqlite::int(r, 0); };
            return -1;
        }
        check::eq("returned", first_of(60), 60);
        next(c, 7);
        check::text("60 kept", rows(c), "1 2 3 4 5 6 7 10 11 60 ");
    };
    check::errors("run", failed);
    check::that("closed", sqlite::close(c));
}
