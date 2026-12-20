// busy_timeout and busy_timeout_yielding: a connection that finds another
// holding the write lock waits up to its timeout and then fails with BUSY, or
// fails at once with 0. PRAGMA busy_timeout reads busy_timeout's value, and 0
// while the yielding handler is set. A timeout below 0, or past SQLite's int,
// isn't cut down to another one: -1 fails at once, and 4294967297, which an
// int32 conversion makes 1, reads as 2147483647, about 24.8 days.
import std;
import os;
import sqlite from "../../";
import check from "../";

fn main() {
    let path = check::temp_db("busy");
    let failed = sqlite::run() {
        let a = sqlite::open(path);
        sqlite::exec(a, "PRAGMA journal_mode = WAL; CREATE TABLE t (n INTEGER)");
        let b = sqlite::open(path);

        fn pragma() -> i64 {
            let s = sqlite::prepare(b, "PRAGMA busy_timeout");
            sqlite::step(s);
            let ms = sqlite::column_i64(s, 0);
            sqlite::finalize(s);
            return ms;
        }
        sqlite::busy_timeout(b, 50);
        check::eq("pragma after busy_timeout 50", pragma(), 50);
        sqlite::busy_timeout(b, 4294967297);
        check::eq("pragma after busy_timeout 4294967297", pragma(), 2147483647);
        sqlite::busy_timeout(b, -1);
        check::eq("pragma after busy_timeout -1", pragma(), 0);
        sqlite::busy_timeout_yielding(b, 50);
        check::eq("pragma after busy_timeout_yielding 50", pragma(), 0);

        sqlite::exec(a, "BEGIN IMMEDIATE");
        fn attempt(yielding: bool, ms: i64) -> i32, i64 {
            if yielding { sqlite::busy_timeout_yielding(b, ms); }
            else { sqlite::busy_timeout(b, ms); }
            let start = clock_ns();
            var code: i32 = 0;
            let tried = sqlite::run() { sqlite::exec(b, "INSERT INTO t VALUES (1)"); };
            for e in tried { code = sqlite::primary(e.code); }
            return code, (clock_ns() - start) / 1000000;
        }
        for yielding in [false, true] {
            let name = if yielding { "yielding " } else { "" };
            let code0, ms0 = attempt(yielding, 0);
            check::eq(str(name, "timeout 0"), code0, sqlite::BUSY);
            check::that(str(name, "timeout 0 fails at once"), ms0 < 20);
            let code_neg, ms_neg = attempt(yielding, -1);
            check::eq(str(name, "timeout -1"), code_neg, sqlite::BUSY);
            check::that(str(name, "timeout -1 fails at once"), ms_neg < 20);
            let code50, ms50 = attempt(yielding, 50);
            check::eq(str(name, "timeout 50"), code50, sqlite::BUSY);
            check::that(str(name, "timeout 50 waits 50 ms"), ms50 >= 50);
        }

        sqlite::exec(a, "COMMIT");
        let code_free, _ = attempt(false, 50);
        check::eq("lock free", code_free, 0);
        let code_free_yielding, _ = attempt(true, 50);
        check::eq("lock free, yielding", code_free_yielding, 0);
        check::that("closed a", sqlite::close(a));
        check::that("closed b", sqlite::close(b));
    };
    check::errors("run", failed);
    check::remove_db(path);
}
