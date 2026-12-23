// A migration that fails, or leaves a broken foreign key, rolls back every
// migration of the run, and foreign_keys is on again after. Foreign keys are
// off while a migration runs, so rebuilding a parent table keeps its children.
import std;
import sqlite from "../../";
import sqlite.migrate;
import hash from "github.com/kaitk/goose-hash@v0.0.10";
import check from "../";

let GOOD = sqlite::Migration {
    name: "20260101000000_good",
    sql:  "CREATE TABLE a (x);\n--> statement-breakpoint\nCREATE TABLE b (y);",
};
let BAD = sqlite::Migration {
    name: "20260102000000_bad",
    sql:  "CREATE TABLE c (z);\n--> statement-breakpoint\nnot sql;",
};

let PARENT = sqlite::Migration {
    name: "20260101000000_parent",
    sql: """
        CREATE TABLE parent (id INTEGER PRIMARY KEY);
        CREATE TABLE child (parent_id INTEGER REFERENCES parent (id) ON DELETE CASCADE);
        INSERT INTO parent VALUES (1);
        INSERT INTO child VALUES (1);
        """,
};
let REBUILD = sqlite::Migration {
    name: "20260102000000_rebuild",
    sql: """
        CREATE TABLE new_parent (id INTEGER PRIMARY KEY, name TEXT);
        --> statement-breakpoint
        INSERT INTO new_parent (id) SELECT id FROM parent;
        --> statement-breakpoint
        DROP TABLE parent;
        --> statement-breakpoint
        ALTER TABLE new_parent RENAME TO parent;
        """,
};
let ORPHAN = sqlite::Migration { name: "20260103000000_orphan", sql: "INSERT INTO child VALUES (2)" };
let NOTHING = sqlite::Migration { name: "20260104000000_nothing", sql: "SELECT 1" };

fn int(db: sqlite::Db, sql) -> i64 {
    let s = sqlite::prepare(db, sql);
    sqlite::step(s);
    let n = sqlite::column_i64(s, 0);
    sqlite::finalize(s);
    return n;
}

fn main() {
    let path = check::temp_db("migrate_rollback");
    check::errors("a failing migration", sqlite::run() {
        let db = sqlite::open(path);
        check::errors("migrate", sqlite::run() { sqlite::migrate(db, [GOOD, BAD]); });
        check::eq("tables left", int(db, "SELECT count(*) FROM sqlite_master"), 0);
        check::eq("foreign_keys after", int(db, "PRAGMA foreign_keys"), 1);
        check::that("not in a transaction", !sqlite::in_transaction(db));
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
    check::errors("foreign keys", sqlite::run() {
        let db = sqlite::open(path);
        check::eq("applied", sqlite::migrate(db, [PARENT, REBUILD]), 2);
        check::eq("children after the rebuild", int(db, "SELECT count(*) FROM child"), 1);
        check::errors("an orphan", sqlite::run() { sqlite::migrate(db, [PARENT, REBUILD, ORPHAN]); });
        check::eq("children", int(db, "SELECT count(*) FROM child"), 1);
        check::eq("recorded", int(db, "SELECT count(*) FROM __drizzle_migrations"), 2);
        check::eq("foreign_keys after", int(db, "PRAGMA foreign_keys"), 1);
        check::errors("an orphan, outside", sqlite::run() { sqlite::exec(db, "INSERT INTO child VALUES (2)"); });
        sqlite::exec(db, "PRAGMA foreign_keys = OFF; INSERT INTO child VALUES (3); PRAGMA foreign_keys = ON");
        check::eq("with an orphan from before, nothing pending", sqlite::migrate(db, [PARENT, REBUILD]), 0);
        check::errors("with an orphan from before, one pending", sqlite::run() {
            sqlite::migrate(db, [PARENT, REBUILD, NOTHING]);
        });
        check::that("closed", sqlite::close(db));
    });
    check::remove_db(path);
}
