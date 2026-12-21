// One Conn opened without NO_MUTEX used by four threads at once, running the
// same SQL through its shared statement cache: the connection's mutex keeps
// the cache and SQLite sound, and close finalizes everything.
import std;
import sqlite from "../../";
import check from "../";

let THREADS = 4;
let ROWS = 500;

struct Done { id: i64, code: i32 }

thread_fn writer(id: i64, c: sqlite::Conn) {
    let failed = sqlite::run() {
        for n in ROWS { sqlite::exec(c, "INSERT INTO t (who, n) VALUES (?, ?)", id, n); }
    };
    var code: i32 = 0;
    for e in failed { code = e.code; }
    qput(Done { id: id, code: code });
}

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (who INTEGER, n INTEGER)");
        var ids: i64[>..] = [];
        for i in THREADS { ids.push(thread_spawn(writer, i, c)); }
        var errors = 0;
        for i in THREADS { if qget<Done>().code != 0 { errors++; } }
        for id in ids { thread_wait(id); }
        check::eq("threads that failed", errors, 0);
        var rows:    i64 = 0;
        var writers: i64 = 0;
        sqlite::query(c, "SELECT count(*), count(DISTINCT who) FROM t") { r =>
            rows = sqlite::int(r, 0);
            writers = sqlite::int(r, 1);
        };
        check::eq("rows", rows, THREADS * ROWS);
        check::eq("writers", writers, THREADS);
        check::eq("statements kept", sqlite::statements(c), 2);
    };
    check::errors("run", failed);
    check::that("closed", sqlite::close(c));
}
