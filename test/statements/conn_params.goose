// Conn query and exec: parameter count checks, overloads up to 10 parameters,
// and IN lists with placeholders and list (including empty lists).
import std;
import sqlite from "../../";
import check from "../";

fn main() {
    var c = sqlite::Conn { db: sqlite::Db {}, .. };
    let failed = sqlite::run() {
        c.db = sqlite::open(":memory:");
        sqlite::exec(c.db, """
            CREATE TABLE msg (
                id INTEGER PRIMARY KEY,
                a INTEGER,
                b INTEGER,
                c INTEGER,
                d INTEGER,
                e REAL,
                f INTEGER,
                g TEXT,
                h TEXT,
                i TEXT
            )
            """);

        print("== parameter count checks");
        check::errors("0 for 1", sqlite::run() {
            sqlite::query(c, "SELECT ?") { r => check::that("no row", false); };
        });
        check::errors("1 for 2", sqlite::run() {
            sqlite::query(c, "SELECT ?, ?", 1) { r => check::that("no row", false); };
        });
        check::errors("1 for 0", sqlite::run() {
            sqlite::query(c, "SELECT 1", 1) { r => check::that("no row", false); };
        });
        check::errors("2 for 1", sqlite::run() {
            sqlite::query(c, "SELECT ?", 1, 2) { r => check::that("no row", false); };
        });
        check::errors("exec missing param", sqlite::run() {
            sqlite::exec(c, "INSERT INTO msg (id, a, b) VALUES (?, ?, ?)", 1, 2);
        });
        sqlite::query(c, "SELECT ?1 + ?1", 21) { r => check::eq("repeated ?1", sqlite::int(r, 0), 42); };
        check::errors("repeated ?1 with 2", sqlite::run() {
            sqlite::query(c, "SELECT ?1 + ?1", 21, 21) { r => check::that("no row", false); };
        });

        print("== 7 to 10 parameters");
        let ins7 = "INSERT INTO msg (id, a, b, c, d, e, g) VALUES (?, ?, ?, ?, ?, ?, ?)";
        check::eq("exec 7", sqlite::exec(c, ins7, 1, 10, 20, 30, 40, 1.5, "seven"), 1);

        let ins10 = "INSERT INTO msg (id, a, b, c, d, e, f, g, h, i) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)";
        var h_buf: u8[>..] = [];
        h_buf.append("eight");
        check::eq("exec 10", sqlite::exec(c, ins10, 2, 11, 21, 31, 41, 2.5, true, "seven", h_buf, sqlite::NO_VALUE),
                  1);
        check::eq("exec 10 second",
                  sqlite::exec(c, ins10, 3, 12, 22, 32, 42, 3.5, false, "other", "nine", "ten"), 1);

        sqlite::query(c, "SELECT id, a, b, c, d, e, f, g, h, i FROM msg WHERE id = ?", 2) { r =>
            check::eq("row 2 id", sqlite::int(r, 0), 2);
            check::eq("row 2 f", sqlite::int(r, 6), 1);
            check::text("row 2 h", sqlite::text(r, 8), "eight");
            check::that("row 2 i null", sqlite::is_null(r, 9));
        };

        var matched = 0;
        sqlite::query(c, "SELECT id FROM msg WHERE a = ? AND b = ? AND c = ? AND d = ? AND e = ? AND f = ? AND g = ?",
                      11, 21, 31, 41, 2.5, true, "seven") { r => matched += sqlite::int(r, 0); };
        check::eq("query 7", matched, 2);

        matched = 0;
        sqlite::query(c,
                      "SELECT id FROM msg WHERE id = ? AND a = ? AND b = ? AND c = ? AND d = ? AND e = ? AND f = ? AND g = ?",
                      3, 12, 22, 32, 42, 3.5, false, "other") { r => matched += sqlite::int(r, 0); };
        check::eq("query 8", matched, 3);

        matched = 0;
        sqlite::query(c,
                      "SELECT id FROM msg WHERE id = ? AND a = ? AND b = ? AND c = ? AND d = ? AND e = ? AND f = ? AND g = ? AND h = ?",
                      3, 12, 22, 32, 42, 3.5, false, "other", "nine") { r => matched += sqlite::int(r, 0); };
        check::eq("query 9", matched, 3);

        matched = 0;
        sqlite::query(c,
                      "SELECT id FROM msg WHERE id = ? AND a = ? AND b = ? AND c = ? AND d = ? AND e = ? AND f = ? AND g = ? AND h = ? AND i = ?",
                      3, 12, 22, 32, 42, 3.5, false, "other", "nine", "ten") { r => matched += sqlite::int(r, 0); };
        check::eq("query 10", matched, 3);

        print("== placeholders");
        check::text("placeholders -1", sqlite::placeholders(-1), "");
        check::text("placeholders 0", sqlite::placeholders(0), "");
        check::text("placeholders 1", sqlite::placeholders(1), "?");
        check::text("placeholders 3", sqlite::placeholders(3), "?, ?, ?");

        print("== IN lists");
        let ids: i64[2] = [1, 3];
        var got: u8[>..] = [];
        let sql_in = str("SELECT id FROM msg WHERE id IN (", sqlite::placeholders(ids.len), ") ORDER BY id");
        sqlite::query(c, sql_in, sqlite::list(ids)) { r => format(got, sqlite::int(r, 0), " "); };
        check::text("in i64", got, "1 3 ");

        var tags: u8[][>..] = [];
        tags.push(str("seven"));
        tags.push(str("missing"));
        got.clear();
        let sql_text = str("SELECT id FROM msg WHERE g IN (", sqlite::placeholders(tags.len),
                           ") AND a >= ? ORDER BY id");
        sqlite::query(c, sql_text, sqlite::list(tags), 11) { r => format(got, sqlite::int(r, 0), " "); };
        check::text("in text + scalar", got, "2 ");

        // Two lists in one query, binding more than 10 values total.
        let many_a: i64[6] = [10, 11, 12, 99, 98, 97];
        let many_b: i64[6] = [20, 22, 88, 87, 86, 85];
        let sql_two = str("SELECT id FROM msg WHERE a IN (", sqlite::placeholders(many_a.len), ") AND b IN (",
                          sqlite::placeholders(many_b.len), ") ORDER BY id");
        got.clear();
        sqlite::query(c, sql_two, sqlite::list(many_a), sqlite::list(many_b)) { r =>
            format(got, sqlite::int(r, 0), " ");
        };
        check::text("two lists (12 params)", got, "1 3 ");

        // Empty list: IN () is false (0 rows), NOT IN () is true (all rows).
        let empty: i64[0] = [];
        let sql_empty = str("SELECT id FROM msg WHERE id IN (", sqlite::placeholders(empty.len), ")");
        check::eq("in empty", sqlite::query(c, sql_empty, sqlite::list(empty)) { r => }, 0);

        let sql_not_empty = str("SELECT id FROM msg WHERE id NOT IN (", sqlite::placeholders(empty.len),
                                ") ORDER BY id");
        check::eq("not in empty", sqlite::query(c, sql_not_empty, sqlite::list(empty)) { r => }, 3);

        let sql_mixed_empty = str("SELECT id FROM msg WHERE a >= ? AND id IN (", sqlite::placeholders(empty.len), ")");
        check::eq("scalar + empty in", sqlite::query(c, sql_mixed_empty, 10, sqlite::list(empty)) { r => }, 0);

        // List count mismatch is caught by check_parameters.
        check::errors("list too long", sqlite::run() {
            sqlite::query(c, "SELECT id FROM msg WHERE id IN (?, ?)", sqlite::list(many_a)) { r => };
        });
        check::errors("list too short", sqlite::run() {
            sqlite::query(c, "SELECT id FROM msg WHERE id IN (?, ?, ?)", sqlite::list(ids)) { r => };
        });
        check::errors("empty list for 1", sqlite::run() {
            sqlite::query(c, "SELECT id FROM msg WHERE id IN (?)", sqlite::list(empty)) { r => };
        });

        // exec with IN list, empty and non-empty.
        let del_empty = str("DELETE FROM msg WHERE id IN (", sqlite::placeholders(empty.len), ")");
        check::eq("exec delete empty", sqlite::exec(c, del_empty, sqlite::list(empty)), 0);
        let del_ids: i64[2] = [1, 2];
        let del_sql = str("DELETE FROM msg WHERE id IN (", sqlite::placeholders(del_ids.len), ")");
        check::eq("exec delete 2", sqlite::exec(c, del_sql, sqlite::list(del_ids)), 2);
        check::eq("remaining", sqlite::query(c, "SELECT id FROM msg") { r => }, 1);
    };
    check::errors("run", failed);
    check::that("close", sqlite::close(c));
}
