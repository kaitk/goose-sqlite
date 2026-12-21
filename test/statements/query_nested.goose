// A query inside the block of another with the same SQL on the same Conn: each
// has its own place and its own parameters, and sees all of its rows, whether
// the inner one ends, returns out, fails, or is in a transaction that rolls
// back, and whether the Conn keeps the outer one's statement or not.
import std;
import sqlite from "../../";
import check from "../";

let SELECT = "SELECT n FROM t WHERE n > ? ORDER BY n";

// Appends n to seen, and fails once there are more than any query here reads,
// so a query that starts again ends the test rather than hang it.
fn saw(seen: u8[>..]&, n: i64) {
    format(seen, n, " ");
    if seen.len > 60 { sqlite::fail(str("started again: ", seen)); }
}

// The first n above low, returning out of the query.
fn first_above(c: sqlite::Conn&, low: i64) -> i64 {
    sqlite::query(c, SELECT, low) { r => return sqlite::int(r, 0); };
    return -1;
}

// The rows above low, with, after each, in brackets, those above it.
fn pairs(c: sqlite::Conn&, low: i64) -> u8[>..] {
    var seen: u8[>..] = [];
    let n = sqlite::query(c, SELECT, low) { r =>
        saw(seen, sqlite::int(r, 0));
        seen.append("[");
        sqlite::query(c, SELECT, sqlite::int(r, 0)) { q => saw(seen, sqlite::int(q, 0)); };
        seen.append("] ");
    };
    format(seen, "rows ", n);
    return seen;
}

fn scenarios(c: sqlite::Conn&) {
    let statements = sqlite::statements(c);
    check::text("the inner one ends", pairs(c, 0), "1 [2 3 ] 2 [3 ] 3 [] rows 3");

    var seen: u8[>..] = [];
    sqlite::query(c, SELECT, 0) { r =>
        saw(seen, sqlite::int(r, 0));
        format(seen, "(", first_above(c, 1), ") ");
    };
    check::text("the inner one returns out", seen, "1 (2) 2 (2) 3 (2) ");

    seen.clear();
    sqlite::query(c, SELECT, 0) { r =>
        saw(seen, sqlite::int(r, 0));
        let errs = sqlite::run() { sqlite::query(c, SELECT, 0) { q => sqlite::fail("stop"); }; };
        format(seen, "(", errs.len, ") ");
    };
    check::text("the inner one fails", seen, "1 (1) 2 (1) 3 (1) ");

    seen.clear();
    sqlite::query(c, SELECT, 0) { r =>
        saw(seen, sqlite::int(r, 0));
        sqlite::query(c, SELECT, 1) { q =>
            saw(seen, sqlite::int(q, 0));
            format(seen, "(", first_above(c, 2), ") ");
        };
    };
    check::text("three deep", seen, "1 2 (3) 3 (3) 2 2 (3) 3 (3) 3 2 (3) 3 (3) ");

    seen.clear();
    check::errors("in a transaction", sqlite::transaction(c.db) {
        sqlite::query(c, SELECT, 0) { r =>
            saw(seen, sqlite::int(r, 0));
            let errs = sqlite::transaction(c.db) {
                sqlite::exec(c, "INSERT INTO t VALUES (?)", 100);
                sqlite::query(c, SELECT, 3) { q => saw(seen, sqlite::int(q, 0)); };
                sqlite::fail("not 100");
            };
        };
    });
    check::text("the inner one rolled back", seen, "1 100 2 100 3 100 ");

    check::text("the next one on its own", pairs(c, 2), "3 [] rows 1");
    check::that("each SQL kept once at most", sqlite::statements(c) <= statements + 2);
}

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (n INTEGER); INSERT INTO t VALUES (1), (2), (3)");
        print("== the outer one kept");
        scenarios(c);
        print("== and the Conn full");
        while sqlite::statements(c) < sqlite::STATEMENTS {
            sqlite::query(c, str("SELECT ", sqlite::statements(c))) { r => };
        }
        scenarios(c);
    };
    check::errors("run", failed);
    check::that("closed", sqlite::close(c));

    // The outer one isn't kept: the Conn is full before SELECT first runs.
    let unkept = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (n INTEGER); INSERT INTO t VALUES (1), (2), (3)");
        while sqlite::statements(c) < sqlite::STATEMENTS {
            sqlite::query(c, str("SELECT ", sqlite::statements(c))) { r => };
        }
        print("== none kept");
        scenarios(c);
    };
    check::errors("run", unkept);
    check::that("closed", sqlite::close(c));
}
