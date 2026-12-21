// sqlite::bytes binds any byte slice (including fixed arrays) as a SQLite BLOB
// in query, exec, and list(values).
import std;
import sqlite from "../../";
import check from "../";

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, "CREATE TABLE t (id INTEGER PRIMARY KEY, b BLOB)");

        // x'6162' is matched by sqlite::bytes("ab") and not by the text "ab".
        sqlite::exec(c.db, "INSERT INTO t (id, b) VALUES (1, x'6162')");
        check::eq("text does not match blob",
                  sqlite::query(c, "SELECT id FROM t WHERE b = ?", "ab") { r => }, 0);
        var matched: i64 = 0;
        check::eq("bytes matches blob",
                  sqlite::query(c, "SELECT id FROM t WHERE b = ?", sqlite::bytes("ab")) { r =>
                      matched = sqlite::int(r, 0);
                  }, 1);
        check::eq("matched id", matched, 1);

        // Fixed array u8[32] (such as a SHA-256 hash) binds through exec and query.
        var hash: u8[32] = default<u8[32]>();
        for i in 32 { hash[i] = (i * 7) as! u8; }
        check::eq("insert fixed u8[32]",
                  sqlite::exec(c, "INSERT INTO t (id, b) VALUES (?, ?)", 2, sqlite::bytes(hash)), 1);
        var got_type:  u8[>..] = [];
        var got_bytes: u8[>..] = [];
        check::eq("select fixed u8[32]",
                  sqlite::query(c, "SELECT typeof(b), b FROM t WHERE b = ?", sqlite::bytes(hash)) { r =>
                      sqlite::text(r, 0, got_type);
                      sqlite::blob(r, 1, got_bytes);
                  }, 1);
        check::text("stored as blob", got_type, "blob");
        check::that("roundtrip bytes", got_bytes == hash);

        // Empty byte slice binds an empty blob, not NULL.
        let empty: u8[0] = [];
        check::eq("insert empty blob",
                  sqlite::exec(c, "INSERT INTO t (id, b) VALUES (?, ?)", 3, sqlite::bytes(empty)), 1);
        var empty_type: u8[>..] = [];
        var empty_len:  i64     = -1;
        var empty_is_null = true;
        sqlite::query(c, "SELECT typeof(b), length(b), b FROM t WHERE id = 3") { r =>
            sqlite::text(r, 0, empty_type);
            empty_len = sqlite::int(r, 1);
            empty_is_null = sqlite::is_null(r, 2);
        };
        check::text("empty stored as blob", empty_type, "blob");
        check::eq("empty length", empty_len, 0);
        check::that("empty is not null", !empty_is_null);
        check::eq("empty matches empty bytes",
                  sqlite::query(c, "SELECT id FROM t WHERE b = ?", sqlite::bytes(empty)) { r => }, 1);
        check::eq("empty does not match empty text",
                  sqlite::query(c, "SELECT id FROM t WHERE b = ?", "") { r => }, 0);

        // Parameter-count check counts sqlite::bytes as 1 parameter.
        check::errors("bytes too many", sqlite::run() {
            sqlite::query(c, "SELECT ?", sqlite::bytes("ab"), 1) { r => };
        });

        // sqlite::bytes inside sqlite::list for IN (...).
        let other: u8[2] = [0, 255];
        var needle: sqlite::Bytes[>..] = [];
        needle.push(sqlite::bytes("ab"));
        needle.push(sqlite::bytes(hash));
        needle.push(sqlite::bytes(other));
        var ids: u8[>..] = [];
        let sql_in = str("SELECT id FROM t WHERE b IN (", sqlite::placeholders(needle.len), ") ORDER BY id");
        sqlite::query(c, sql_in, sqlite::list(needle)) { r => format(ids, sqlite::int(r, 0), " "); };
        check::text("in list of bytes", ids, "1 2 ");
    };
    check::errors("run", failed);
    check::that("close", sqlite::close(c));
}
