import pytest
from pydantic import ValidationError

from routes.file_v2_routes import EncryptedPathBatch, EncryptedPathUpdate


def test_batch_rejects_duplicate_file_ids():
    item = dict(file_id="f1", expected_path_version=0,
                relative_path_ciphertext=None)
    with pytest.raises(ValidationError):
        EncryptedPathBatch(zk_proof_token="proof", updates=[item, item])


def test_batch_is_bounded_and_plaintext_is_not_part_of_contract():
    batch = EncryptedPathBatch(
        zk_proof_token="proof",
        updates=[EncryptedPathUpdate(
            file_id="f1", expected_path_version=0,
            relative_path_ciphertext=None,
        )],
    )
    assert set(batch.model_dump()) == {"zk_proof_token", "updates"}
    assert "relative_path" not in batch.model_dump()["updates"][0]
