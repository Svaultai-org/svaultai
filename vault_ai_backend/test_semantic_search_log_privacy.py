"""Semantic search must not write private file metadata to server logs."""

import asyncio
import importlib


def test_hybrid_candidate_metadata_stays_out_of_server_log(monkeypatch, capsys):
    monkeypatch.setenv(
        "DATABASE_URL", "postgresql://invalid:invalid@127.0.0.1:1/invalid",
    )
    monkeypatch.setenv("OPENAI_API_KEY", "test-key")
    monkeypatch.setenv(
        "CORS_ALLOWED_ORIGIN_REGEX", "^https://app[.]svaultai[.]com$",
    )
    main = importlib.import_module("main")

    async def hybrid_hits(*args, **kwargs):
        return [{
            "id": "synthetic-file-id",
            "saved_name": "private-name-canary",
            "doc_type": "private-type-canary",
            "reasons": ["private-reason-canary"],
            "score": 1.0,
        }]

    monkeypatch.setattr(main, "hybrid_retrieve_files", hybrid_hits)
    monkeypatch.setattr(
        main, "_lookup_file_by_id",
        lambda vault_id, file_id: {
            "file_name": "private-name-canary",
            "saved_name": "private-name-canary",
        },
    )
    monkeypatch.setattr(
        main, "_build_structured_asset_reply",
        lambda asset, asset_name: "owner-only result",
    )

    result = asyncio.run(main._handle_search_memory_intent(
        "owner-vault", "find my file", b"x" * 32,
    ))
    captured = capsys.readouterr()

    assert result == "owner-only result"
    assert "private-name-canary" not in captured.out + captured.err
    assert "private-type-canary" not in captured.out + captured.err
    assert "private-reason-canary" not in captured.out + captured.err
