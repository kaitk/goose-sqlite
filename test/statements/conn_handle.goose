// Conn is a handle: copies share the same connection and statement cache,
// whether passed to an untyped parameter, passed by value, or stored in a
// struct field.
import std;
import sqlite from "../../";
import check from "../";

fn count(c) -> i64 {
    var n: i64 = 0;
    sqlite::query(c, "SELECT count(*) FROM t") { r => n = sqlite::int(r, 0); };
    return n;
}

fn add(c, v: i64) -> i64 { sqlite::exec(c, "INSERT INTO t VALUES (?)", v) }

fn sum_by_value(c: sqlite::Conn) -> i64 {
    var s: i64 = 0;
    sqlite::query(c, "SELECT sum(v) FROM t") { r => s = sqlite::int(r, 0); };
    return s;
}

struct Store { c: sqlite::Conn }

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (v INTEGER)");

        // Untyped parameters bind Conn by value; statements are still kept on c.
        check::eq("add 1", add(c, 1), 1);
        check::eq("add 2", add(c, 2), 1);
        check::eq("count", count(c), 2);
        check::eq("statements after untyped", sqlite::statements(c), 2);

        // By-value typed parameter shares the same cache.
        check::eq("sum", sum_by_value(c), 3);
        check::eq("statements after by-value", sqlite::statements(c), 3);

        // A copy stored in a struct field shares the original's cache.
        let store = Store { c: c };
        check::eq("struct add", add(store.c, 10), 1);
        check::eq("struct count", count(store.c), 3);
        check::eq("struct sum", sum_by_value(store.c), 13);
        check::eq("statements reused through struct", sqlite::statements(c), 3);
        check::eq("struct sees same count", sqlite::statements(store.c), 3);

        // A new query through the struct is visible on the original Conn too.
        var max_v: i64 = 0;
        sqlite::query(store.c, "SELECT max(v) FROM t") { r => max_v = sqlite::int(r, 0); };
        check::eq("max", max_v, 10);
        check::eq("original sees struct query", sqlite::statements(c), 4);

        // Closing a copy while a cached query is active returns false and
        // leaves the enclosing query running to completion.
        var seen: u8[>..] = [];
        var closed_mid = true;
        sqlite::query(c, "SELECT v FROM t ORDER BY v") { r =>
            let v = sqlite::int(r, 0);
            if v == 1 { closed_mid = sqlite::close(store.c); }
            format(seen, v, " ");
        };
        check::that("close during active query returns false", !closed_mid);
        check::text("active query finished", seen, "1 2 10 ");
    };
    check::errors("run", failed);
    check::that("close", sqlite::close(c));
    check::eq("statements after close", sqlite::statements(c), 0);
}
