// A write statement that the program leaves unfinished inside a nested
// transaction. SQLite then can't release the savepoint after rolling it back,
// and it stays open: the enclosing transactions must still undo, or keep, all
// of their own changes, whether the inner block fails or returns out.
import std;
import sqlite from "../../";
import check from "../";

// Steps s, an INSERT ... RETURNING, once in a transaction, then returns out of
// it or fails.
fn step_once(db: sqlite::Db, s: sqlite::Stmt, out: bool) -> bool {
    let errs = sqlite::transaction(db) {
        check::that("a row", sqlite::step(s));
        if out { return true; }
        sqlite::fail("stop");
    };
    check::errors("inner", errs);
    return false;
}

// The rows of t, in order, as "1 2 3 ".
fn rows(db: sqlite::Db) -> u8[>..] {
    let s = sqlite::prepare(db, "SELECT n FROM t ORDER BY n");
    var ns: u8[>..] = [];
    while sqlite::step(s) { format(ns, sqlite::column_i64(s, 0), " "); }
    sqlite::finalize(s);
    return ns;
}

fn scenario(db: sqlite::Db, out: bool) {
    print(if out { "== the inner block returns out" } else { "== the inner block fails" });
    sqlite::exec(db, "DELETE FROM t");
    let s = sqlite::prepare(db, "INSERT INTO t VALUES (100) RETURNING n");

    check::errors("the middle one fails", sqlite::transaction(db) {
        sqlite::exec(db, "INSERT INTO t VALUES (1)");
        check::errors("middle", sqlite::transaction(db) {
            sqlite::exec(db, "INSERT INTO t VALUES (2)");
            step_once(db, s, out);
            sqlite::reset(s);
            sqlite::exec(db, "INSERT INTO t VALUES (3)");
            sqlite::fail("not 2 or 3");
        });
        sqlite::exec(db, "INSERT INTO t VALUES (4)");
    });
    check::text("1 and 4 committed", rows(db), "1 4 ");

    check::errors("every other one succeeds", sqlite::transaction(db) {
        check::errors("middle", sqlite::transaction(db) {
            sqlite::exec(db, "INSERT INTO t VALUES (5)");
            step_once(db, s, out);
            sqlite::reset(s);
            check::errors("a second inner one", sqlite::transaction(db) {
                sqlite::exec(db, "INSERT INTO t VALUES (6)");
            });
            check::errors("a third, failing", sqlite::transaction(db) {
                sqlite::exec(db, "INSERT INTO t VALUES (7)");
                sqlite::fail("not 7");
            });
        });
    });
    check::text("5 and 6 committed too", rows(db), "1 4 5 6 ");

    // Never reset, the statement also fails the enclosing RELEASE and COMMIT.
    check::errors("still unfinished", sqlite::transaction(db) {
        check::errors("middle", sqlite::transaction(db) {
            sqlite::exec(db, "INSERT INTO t VALUES (8)");
            step_once(db, s, out);
        });
        sqlite::exec(db, "INSERT INTO t VALUES (9)");
    });
    check::that("out of the transaction", !sqlite::in_transaction(db));
    sqlite::finalize(s);
    check::text("8 and 9 rolled back", rows(db), "1 4 5 6 ");

    // The program's own savepoint around, and one inside that it leaves open.
    sqlite::exec(db, "SAVEPOINT goose_sqlite");
    check::errors("in the program's savepoint", sqlite::transaction(db) {
        sqlite::exec(db, "INSERT INTO t VALUES (10)");
        sqlite::exec(db, "SAVEPOINT goose_sqlite");
        sqlite::exec(db, "INSERT INTO t VALUES (11)");
        sqlite::fail("not 10 or 11");
    });
    sqlite::exec(db, "INSERT INTO t VALUES (12)");
    sqlite::exec(db, "RELEASE goose_sqlite");
    check::that("the program's RELEASE commits", !sqlite::in_transaction(db));
    check::text("only 12 added", rows(db), "1 4 5 6 12 ");
}

fn main() {
    let failed = sqlite::run() {
        let db = sqlite::open(":memory:");
        sqlite::exec(db, "CREATE TABLE t (n INTEGER)");
        scenario(db, false);
        scenario(db, true);
        check::that("closed", sqlite::close(db));
    };
    check::errors("run", failed);
}
