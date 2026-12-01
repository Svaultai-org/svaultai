"""Synthetic exact-media tests; no real vault data or provider requests."""

import hashlib
import unittest
from unittest.mock import patch

from vault_private_audio_video import (
    MAX_PRIVATE_AV_BYTES, PrivateMediaError, inspect_private_av,
    transcribe_approved,
)
import vault_private_audio_video as av


MP3 = b"ID3" + b"\x00" * 20
MP4 = b"\x00\x00\x00\x18ftypisom" + b"\x00" * 12


class PrivateAudioVideoApprovalTests(unittest.TestCase):
    def packet(self, *, kind="audio", mime="audio/mpeg", source=MP3):
        return inspect_private_av(
            file_id="synthetic-file-1", media_kind=kind,
            mime_type=mime, question="What is said?", source=source,
        )

    def test_audio_and_video_packet_hash_exact_bytes(self):
        for kind, mime, source in (
            ("audio", "audio/mpeg", MP3),
            ("video", "video/mp4", MP4),
        ):
            packet = self.packet(kind=kind, mime=mime, source=source)
            self.assertEqual(packet.byte_sha256, hashlib.sha256(source).hexdigest())
            self.assertEqual(len(packet.approval_sha256()), 64)
            self.assertEqual(packet.provider_file_name.split(".")[-1],
                             "mp3" if kind == "audio" else "mp4")

    def test_denial_and_changed_packet_never_call_provider(self):
        packet = self.packet()
        sent = []
        def provider(*args):
            sent.append(args)
            return "synthetic speech"
        with self.assertRaisesRegex(PrivateMediaError, "approval_invalid"):
            transcribe_approved(
                packet=packet, source=MP3,
                consume_exact_approval=lambda _: False, provider=provider,
            )
        with self.assertRaisesRegex(PrivateMediaError, "packet_changed"):
            transcribe_approved(
                packet=packet, source=MP3 + b"X",
                consume_exact_approval=lambda _: True, provider=provider,
            )
        self.assertEqual(sent, [])

    def test_approval_consumed_once_before_transcription(self):
        packet = self.packet()
        calls = []
        def consume(digest):
            calls.append(("consume", digest))
            return True
        def provider(actual, source):
            calls.append(("provider", actual.provider_file_name))
            self.assertEqual(source, MP3)
            return "hello\x00 world"
        result = transcribe_approved(
            packet=packet, source=MP3,
            consume_exact_approval=consume, provider=provider,
        )
        self.assertEqual(result, ("hello world", False))
        self.assertEqual(calls, [
            ("consume", packet.approval_sha256()),
            ("provider", "recording.mp3"),
        ])

    def test_bad_signature_and_oversize_fail_closed(self):
        with self.assertRaisesRegex(PrivateMediaError, "format_invalid"):
            self.packet(source=b"A" * 20)
        with self.assertRaisesRegex(PrivateMediaError, "size_invalid"):
            self.packet(source=MP3 + b"A" * MAX_PRIVATE_AV_BYTES)
        with self.assertRaisesRegex(PrivateMediaError, "format_invalid"):
            self.packet(kind="video", mime="video/mp4", source=MP3)

    def test_provider_error_is_sanitized(self):
        def leak(*_):
            raise RuntimeError("provider included original secret filename")
        with self.assertRaisesRegex(PrivateMediaError, "transcription_failed") as caught:
            transcribe_approved(
                packet=self.packet(), source=MP3,
                consume_exact_approval=lambda _: True, provider=leak,
            )
        self.assertNotIn("secret filename", str(caught.exception))

    def test_real_sdk_builds_one_in_memory_generic_upload(self):
        import httpx
        import openai

        requests = []
        def handler(request):
            requests.append(request)
            body = request.read()
            self.assertIn(b'recording.mp3', body)
            self.assertIn(b'gpt-transcribe', body)
            self.assertIn(MP3, body)
            self.assertNotIn(b'private-name', body)
            return httpx.Response(200, json={"text": "synthetic speech"})

        real_openai = openai.OpenAI
        def fake_openai(**kwargs):
            self.assertEqual(kwargs["max_retries"], 0)
            return real_openai(
                api_key="synthetic", http_client=httpx.Client(
                    transport=httpx.MockTransport(handler),
                ), **kwargs,
            )

        with patch.object(openai, "OpenAI", fake_openai):
            self.assertEqual(av._openai_transcribe(self.packet(), MP3),
                             "synthetic speech")
        self.assertEqual(len(requests), 1)


if __name__ == "__main__":
    unittest.main()
