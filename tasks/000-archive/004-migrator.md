# 004: The migrator

Status: done (2026-12-19).

Plod's task 069 asks for a migrator that applies a program's SQL files in order,
records each file's SHA-256, and refuses a file changed after it ran, compatible with
the hashed layout snowtime-native and drizzle-orm use, so one database file opens from
either program. A Plod program needs it before its first table.

The rest of task 069's list stays where it is: the writer and reader lanes are Plod's
wiring; the statement cache is `Conn`'s, which keeps up to 32 statements and prepares
the rest each time rather than evict; and the transaction block's result form is
task 003.

## Acceptance criteria

- [x] `sqlite::migrate(db, migrations)` applies a list of `Migration { name, sql }` in
      order, splitting each at `--> statement-breakpoint`, and records each in
      `__drizzle_migrations` as drizzle-orm does
- [x] It skips the recorded ones, and refuses a recorded one that changed or is gone,
      a list out of order, and a name without its time
- [x] Foreign keys off during the run and `foreign_key_check` before `COMMIT`; any
      failure rolls back the whole run, and `foreign_keys` ends as it began
- [x] Tests in `test/migrations/`, on fixtures in drizzle-kit's layout, with their
      hashes checked against `shasum -a 256`
- [x] The README, `docs/architecture.md`, and `docs/decisions.md`
- [x] `scripts/test.sh` passes
