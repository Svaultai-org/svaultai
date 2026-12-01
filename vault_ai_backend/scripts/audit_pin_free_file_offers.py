"""Count file-offer readiness in a disconnected database clone.

Prints aggregate counts only.  Never prints account identifiers or content.
Run with DATABASE_URL pointing at a QA clone, not production.
"""

import os

import psycopg2

from routes.auth_zk_routes import (
    _pin_free_legacy_file_download_ready,
    _pin_free_legacy_file_list_ready,
    _pin_free_ready_v2_files_consistent,
)


def main() -> None:
    url = os.environ["DATABASE_URL"]
    if "svaultai_qa" not in url:
        raise SystemExit("Refusing a non-QA database")
    conn = psycopg2.connect(url)
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT vault_id::text FROM vaults "
            "WHERE opaque_registration_record IS NOT NULL"
        )
        vault_ids = [row[0] for row in cur.fetchall()]
        counts = {
            "opaque_vaults": len(vault_ids),
            "v2_consistent": 0,
            "file_list_ready": 0,
            "file_download_ready": 0,
        }
        for vault_id in vault_ids:
            consistent = _pin_free_ready_v2_files_consistent(conn, vault_id)
            listed = _pin_free_legacy_file_list_ready(
                conn, vault_id, allow_ready_v2=True
            )
            downloaded = _pin_free_legacy_file_download_ready(
                conn,
                vault_id,
                chunked_route_enabled=True,
                allow_ready_v2=True,
            )
            counts["v2_consistent"] += int(consistent)
            counts["file_list_ready"] += int(listed)
            counts["file_download_ready"] += int(downloaded)
        for key, count in counts.items():
            print(f"{key}={count}")
    finally:
        conn.rollback()
        conn.close()


if __name__ == "__main__":
    main()
