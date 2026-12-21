// One Conn opened without NO_MUTEX used by four threads at once, running
// concurrent writes with different affected-row counts through its shared
// statement cache: the connection's mutex keeps the cache, SQLite, and each
// exec's change count sound, and close finalizes everything.
import std;
import sqlite from "../../";
import check from "../";

let WRITERS = 2;
let NOOPS = 2;
let ROWS = 500;

struct Done { id: i64, code: i32, wrong_changes: i64 }

thread_fn writer(id: i64, c: sqlite::Conn) {
    var wrong: i64 = 0;
    let failed = sqlite::run() {
        for n in ROWS {
            if sqlite::exec(c, "INSERT INTO t (who, n) VALUES (?, ?)", id, n) != 1 { wrong++; }
        }
    };
    var code: i32 = 0;
    for e in failed { code = e.code; }
    qput(Done { id: id, code: code, wrong_changes: wrong });
}

thread_fn noop_updater(id: i64, c: sqlite::Conn) {
    var wrong: i64 = 0;
    let failed = sqlite::run() {
        for n in ROWS {
            if sqlite::exec(c, "UPDATE t SET n = ? WHERE who = -1", n) != 0 { wrong++; }
        }
    };
    var code: i32 = 0;
    for e in failed { code = e.code; }
    qput(Done { id: id, code: code, wrong_changes: wrong });
}

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (who INTEGER, n INTEGER)");
        var ids: i64[>..] = [];
        for i in WRITERS { ids.push(thread_spawn(writer, i, c)); }
        for i in NOOPS { ids.push(thread_spawn(noop_updater, i, c)); }
        var errors = 0;
        var wrong_changes: i64 = 0;
        for i in WRITERS + NOOPS {
            let d = qget<Done>();
            if d.code != 0 { errors++; }
            wrong_changes += d.wrong_changes;
        }
        for id in ids { thread_wait(id); }
        check::eq("threads that failed", errors, 0);
        check::eq("wrong change counts", wrong_changes, 0);
        var rows:    i64 = 0;
        var writers: i64 = 0;
        sqlite::query(c, "SELECT count(*), count(DISTINCT who) FROM t") { r =>
            rows = sqlite::int(r, 0);
            writers = sqlite::int(r, 1);
        };
        check::eq("rows", rows, WRITERS * ROWS);
        check::eq("writers", writers, WRITERS);
        check::eq("statements kept", sqlite::statements(c), 3);
    };
    check::errors("run", failed);
    check::that("closed", sqlite::close(c));
}
