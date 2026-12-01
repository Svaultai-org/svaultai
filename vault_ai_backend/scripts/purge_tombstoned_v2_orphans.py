"""Remove V2 records left by explicitly deleted vaults.

Dry run is the default. Apply requires an exact count and fingerprint from a
fresh dry run, plus the V2 parent-write guard migration. No IDs or content are
printed. Take a database backup before applying to production.
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))


TABLES = (
    "file_v2_records",
    "wallet_backup_v2_records",
    "wallet_v2_records",
)
GUARD_REVISION = "0063_v2_vault_parent_write_guard"
ALLOWED_DELETION_REASONS = ("user_requested", "development_full_user_wipe")


def get_db():
    from vault_core import get_db as connect
    return connect()


def _digest(rows: list[tuple[str, str, int]]) -> str:
    lines = [
        f"{table}:{hashlib.sha256(vault_id.encode()).hexdigest()}:{count}"
        for table, vault_id, count in rows
    ]
    return hashlib.sha256("\n".join(sorted(lines)).encode()).hexdigest()


def _inventory(cur) -> list[tuple[str, str, int]]:
    rows = []
    for table in TABLES:
        cur.execute(
            f"""SELECT t.vault_id, COUNT(*)
                  FROM {table} t
                 WHERE NOT EXISTS (
                   SELECT 1 FROM vaults v WHERE v.vault_id::text = t.vault_id
                 )
                 GROUP BY t.vault_id"""
        )
        rows.extend((table, str(vault_id), int(count))
                    for vault_id, count in cur.fetchall())
    return rows


def _require_explicit_delete_tombstones(cur, rows) -> None:
    hashes = {
        hashlib.sha256(vault_id.encode()).hexdigest()
        for _table, vault_id, _count in rows
    }
    if not hashes:
        return
    cur.execute(
        """SELECT DISTINCT hashed_vault_id
             FROM vault_deletion_tombstones
            WHERE deletion_reason = ANY(%s)
              AND hashed_vault_id = ANY(%s)""",
        (list(ALLOWED_DELETION_REASONS), list(hashes)),
    )
    matched = {str(row[0]) for row in cur.fetchall()}
    if matched != hashes:
        raise RuntimeError("orphan records without explicit-deletion tombstones")


def _require_parent_write_guards(cur) -> None:
    """Check the installed guards, independent of later Alembic revisions."""
    cur.execute(
        """SELECT COUNT(*)
             FROM pg_trigger t
             JOIN pg_class c ON c.oid = t.tgrelid
             JOIN pg_namespace n ON n.oid = c.relnamespace
             JOIN pg_proc p ON p.oid = t.tgfoid
            WHERE n.nspname = 'public'
              AND c.relname = ANY(%s)
              AND t.tgname = 'v2_vault_parent_write_guard'
              AND p.proname = 'v2_vault_require_parent'
              AND NOT t.tgisinternal
              AND t.tgenabled <> 'D'""",
        (list(TABLES),),
    )
    if int(cur.fetchone()[0]) != len(TABLES):
        raise RuntimeError("V2 parent-write guard migration is required")


def run(*, apply: bool, expected_records: int | None,
        expected_vaults: int | None, expected_digest: str | None) -> dict:
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute("SELECT version_num FROM alembic_version")
        version = str(cur.fetchone()[0])
        rows = _inventory(cur)
        _require_explicit_delete_tombstones(cur, rows)
        records = sum(count for _table, _vault, count in rows)
        vaults = len({vault for _table, vault, _count in rows})
        digest = _digest(rows)
        result = {
            "schema_version": version,
            "orphan_records": records,
            "orphan_vaults": vaults,
            "inventory_sha256": digest,
            "applied": False,
        }
        if not apply:
            conn.rollback()
            return result
        _require_parent_write_guards(cur)
        if (expected_records != records or expected_vaults != vaults
                or expected_digest != digest):
            raise RuntimeError("orphan inventory changed since dry run")
        deleted = 0
        for table in TABLES:
            ids = [vault for name, vault, _count in rows if name == table]
            if not ids:
                continue
            cur.execute(
                f"""DELETE FROM {table} t
                     WHERE t.vault_id = ANY(%s)
                       AND NOT EXISTS (
                         SELECT 1 FROM vaults v
                          WHERE v.vault_id::text = t.vault_id
                       )""",
                (ids,),
            )
            deleted += cur.rowcount
        if deleted != records:
            raise RuntimeError("orphan deletion count changed")
        if _inventory(cur):
            raise RuntimeError("orphan cleanup incomplete")
        conn.commit()
        result["applied"] = True
        return result
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--expected-records", type=int)
    parser.add_argument("--expected-vaults", type=int)
    parser.add_argument("--expected-digest")
    args = parser.parse_args()
    if args.apply and (args.expected_records is None or args.expected_vaults is None
                       or args.expected_digest is None):
        parser.error("--apply requires all three exact dry-run expectations")
    result = run(
        apply=args.apply,
        expected_records=args.expected_records,
        expected_vaults=args.expected_vaults,
        expected_digest=args.expected_digest,
    )
    for key, value in result.items():
        print(f"{key}={value}")


if __name__ == "__main__":
    main()
