import io
import tarfile
import zipfile
from unittest.mock import patch

import vault_archive_indexing as archives


def test_zip_directory_cap_precedes_zipfile_allocation():
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as zf:
        zf.writestr("a.txt", "a")
        zf.writestr("b.txt", "b")
    with patch.object(archives, "MAX_ZIP_PARSED_ENTRIES", 1), patch.object(
        archives.zipfile, "ZipFile", side_effect=AssertionError("parsed")
    ):
        report = archives.index_archive(data.getvalue(), file_name="x.zip")
    assert not report["ok"]
    assert report["error"] == "zip directory too large"


def test_tar_gzip_stops_before_expanding_oversized_entry():
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as tf:
        payload = b"x" * (archives.MAX_PER_INNER_FILE_BYTES + 1)
        info = tarfile.TarInfo("big.txt")
        info.size = len(payload)
        tf.addfile(info, io.BytesIO(payload))
        later = tarfile.TarInfo("later.txt")
        later.size = 2
        tf.addfile(later, io.BytesIO(b"ok"))
    report = archives.index_archive(data.getvalue(), file_name="x.tar.gz")
    assert report["truncated_by_size_cap"]
    assert report["inner_file_count"] == 0
