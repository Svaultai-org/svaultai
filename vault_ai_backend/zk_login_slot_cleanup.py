"""Bounded cleanup for abandoned OPAQUE login and verification slots."""

from __future__ import annotations

import asyncio
import logging


logger = logging.getLogger(__name__)

SLOT_SWEEP_BATCH_SIZE = 128
SLOT_SWEEP_MAX_BATCHES = 32
SLOT_SWEEP_INTERVAL_SECONDS = 30.0


def sweep_expired_login_slots() -> int:
    """Delete expired slots in short transactions without touching live slots.

    A slot may be created by login-init, verify-init, or proof issuance. Finalize
    consumes only the slot it receives, so an abandoned exchange needs this
    independent sweep even when no more login attempts occur.
    """
    from vault_core import get_db

    conn = get_db()
    deleted = 0
    try:
        for _ in range(SLOT_SWEEP_MAX_BATCHES):
            with conn.cursor() as cur:
                cur.execute("SET LOCAL statement_timeout = '3s'")
                cur.execute(
                    """
                    DELETE FROM vault_zk_login_slots AS slots
                    USING (
                        SELECT slot_id FROM vault_zk_login_slots
                        WHERE expires_at <= NOW()
                        ORDER BY expires_at, slot_id
                        LIMIT %s
                        FOR UPDATE SKIP LOCKED
                    ) AS expired
                    WHERE slots.slot_id = expired.slot_id
                    """,
                    (SLOT_SWEEP_BATCH_SIZE,),
                )
                batch_deleted = cur.rowcount
            conn.commit()
            deleted += batch_deleted
            if batch_deleted < SLOT_SWEEP_BATCH_SIZE:
                break
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
    return deleted


async def run_expired_login_slot_cleanup() -> None:
    """Sweep at startup and periodically; finish an in-flight sweep on stop."""
    while True:
        sweep = asyncio.create_task(asyncio.to_thread(sweep_expired_login_slots))
        try:
            deleted = await asyncio.shield(sweep)
        except asyncio.CancelledError:
            # The database thread cannot be cancelled. Let it return its
            # connection before the app closes the shared connection pool.
            try:
                await sweep
            except Exception:
                pass
            raise
        except Exception as exc:
            logger.warning(
                "expired OPAQUE slot cleanup failed; retrying: %s",
                type(exc).__name__,
            )
        else:
            if deleted:
                logger.info("expired OPAQUE slot cleanup deleted %d rows", deleted)
        await asyncio.sleep(SLOT_SWEEP_INTERVAL_SECONDS)
