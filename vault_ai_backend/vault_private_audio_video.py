"""Bounded, one-use transcription of a client-decrypted private recording.

This module does not obtain vault keys, persist plaintext, extract video with
ffmpeg, or issue approval tickets. Its caller must atomically consume the
session-bound exact packet ticket before invoking ``transcribe_approved``.
"""

from __future__ import annotations

import hashlib
import io
import json
import re
from dataclasses import dataclass
from typing import Callable


# OpenAI's transcription file limit is 25 MB. Leave room for multipart framing.
MAX_PRIVATE_AV_BYTES = 24_000_000
MAX_TRANSCRIPT_BYTES = 256 * 1024
MAX_QUESTION_BYTES = 4 * 1024
TRANSCRIPTION_MODEL = "gpt-transcribe"
_FILE_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")

_AUDIO_FORMATS = {
    "mp3": ("audio/mpeg", "recording.mp3"),
    "m4a": ("audio/mp4", "recording.m4a"),
    "wav": ("audio/wav", "recording.wav"),
    "ogg": ("audio/ogg", "recording.ogg"),
    "flac": ("audio/flac", "recording.flac"),
    "webm": ("audio/webm", "recording.webm"),
}
_VIDEO_FORMATS = {"mp4": ("video/mp4", "recording.mp4")}


class PrivateMediaError(ValueError):
    """A safe code that can be returned without revealing media content."""


@dataclass(frozen=True)
class PrivateAVPacket:
    file_id: str
    media_kind: str
    mime_type: str
    question: str
    byte_sha256: str
    size_bytes: int
    provider_file_name: str

    def approval_sha256(self) -> str:
        # Same six-field canonical packet as the image/PDF media approval.
        fields = {
            "file_id": self.file_id,
            "media_kind": self.media_kind,
            "mime_type": self.mime_type,
            "question": self.question,
            "byte_sha256": self.byte_sha256,
            "size_bytes": self.size_bytes,
        }
        canonical = json.dumps(
            fields, sort_keys=True, separators=(",", ":"), ensure_ascii=False,
        ).encode("utf-8")
        return hashlib.sha256(canonical).hexdigest()


def _has_expected_signature(data: bytes, media_format: str) -> bool:
    if media_format == "mp3":
        return data.startswith(b"ID3") or (
            len(data) >= 2 and data[0] == 0xff and data[1] & 0xe0 == 0xe0
        )
    if media_format in ("m4a", "mp4"):
        return len(data) >= 16 and data[4:8] == b"ftyp"
    if media_format == "wav":
        return len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WAVE"
    if media_format == "ogg":
        return data.startswith(b"OggS")
    if media_format == "flac":
        return data.startswith(b"fLaC")
    if media_format == "webm":
        return data.startswith(b"\x1aE\xdf\xa3")
    return False


def inspect_private_av(
    *, file_id: str, media_kind: str, mime_type: str,
    question: str, source: bytes,
) -> PrivateAVPacket:
    """Validate exact in-memory bytes before any provider call or approval use."""
    if not _FILE_ID.fullmatch(file_id):
        raise PrivateMediaError("private_media_file_invalid")
    if not isinstance(source, bytes) or not 16 <= len(source) <= MAX_PRIVATE_AV_BYTES:
        raise PrivateMediaError("private_media_size_invalid")
    if not isinstance(question, str) or not 0 < len(question.encode("utf-8")) <= MAX_QUESTION_BYTES:
        raise PrivateMediaError("private_media_question_invalid")
    formats = _AUDIO_FORMATS if media_kind == "audio" else (
        _VIDEO_FORMATS if media_kind == "video" else {}
    )
    selected = next(
        ((extension, name) for extension, (mime, name) in formats.items()
         if mime == mime_type), None,
    )
    if selected is None or not _has_expected_signature(source, selected[0]):
        raise PrivateMediaError("private_media_format_invalid")
    return PrivateAVPacket(
        file_id=file_id, media_kind=media_kind,
        mime_type=mime_type, question=question,
        byte_sha256=hashlib.sha256(source).hexdigest(),
        size_bytes=len(source), provider_file_name=selected[1],
    )


def _openai_transcribe(packet: PrivateAVPacket, source: bytes) -> str:
    # Import lazily so validation and approval never require an API client.
    from openai import OpenAI

    # Disable SDK retries: one consumed approval permits one provider request.
    client = OpenAI(timeout=60.0, max_retries=0)
    stream = io.BytesIO(source)
    stream.name = packet.provider_file_name
    try:
        answer = client.audio.transcriptions.create(
            model=TRANSCRIPTION_MODEL,
            file=(packet.provider_file_name, stream, packet.mime_type),
            response_format="json",
        )
        return answer.text
    finally:
        stream.close()


def transcribe_approved(
    *, packet: PrivateAVPacket, source: bytes,
    consume_exact_approval: Callable[[str], bool],
    provider: Callable[[PrivateAVPacket, bytes], str] = _openai_transcribe,
) -> tuple[str, bool]:
    """Consume the exact ticket before the sole provider request.

    ``consume_exact_approval`` must atomically bind the digest to vault,
    session token, file, and expiry. Failed requests do not restore the ticket.
    """
    validated = inspect_private_av(
        file_id=packet.file_id, media_kind=packet.media_kind,
        mime_type=packet.mime_type, question=packet.question, source=source,
    )
    if validated != packet:
        raise PrivateMediaError("private_media_packet_changed")
    if not consume_exact_approval(packet.approval_sha256()):
        raise PrivateMediaError("private_media_approval_invalid")
    try:
        result = provider(packet, source)
    except Exception:
        # Provider exceptions can include request metadata. Do not return them.
        raise PrivateMediaError("private_media_transcription_failed") from None
    if not isinstance(result, str):
        raise PrivateMediaError("private_media_transcription_failed")
    cleaned = "".join(ch for ch in result if ch >= " " or ch in "\n\t").strip()
    if not cleaned:
        raise PrivateMediaError("private_media_transcript_empty")
    encoded = cleaned.encode("utf-8")
    if len(encoded) <= MAX_TRANSCRIPT_BYTES:
        return cleaned, False
    return encoded[:MAX_TRANSCRIPT_BYTES].decode("utf-8", errors="ignore"), True
