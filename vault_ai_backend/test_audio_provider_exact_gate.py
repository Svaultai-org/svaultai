"""Cloud transcription cannot run from a standing per-file opt-in alone."""

from __future__ import annotations

from unittest import mock

import pytest

import vault_audio_transcription as audio
import vault_audio_worker
import vault_video_transcription as video
import vault_video_worker
from vault_ai_analysis_consent import trusted_file_cloud_analysis_turn


def test_default_audio_sink_refuses_exact_bytes_even_after_file_opt_in():
    with mock.patch.object(
        audio, "_TRANSCRIBE_ENGINE", audio._default_engine,
    ), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), trusted_file_cloud_analysis_turn(
        "owner-vault", "recording-1", "media",
    ) as allowed, mock.patch(
        "openai.OpenAI",
        side_effect=AssertionError("audio bytes reached OpenAI"),
    ) as provider:
        assert allowed
        with pytest.raises(
            audio.AudioTranscriptionError,
            match="exact_media_approval_required",
        ):
            audio.transcribe_audio(
                file_name="memo.wav",
                file_bytes=b"synthetic private audio",
                content_type="audio/wav",
            )
    provider.assert_not_called()


def test_video_path_refuses_extracted_audio_after_file_opt_in():
    with mock.patch.object(
        audio, "_TRANSCRIBE_ENGINE", audio._default_engine,
    ), mock.patch.object(
        video, "_EXTRACTION_ENGINE", return_value=b"synthetic audio",
    ), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), trusted_file_cloud_analysis_turn(
        "owner-vault", "video-1", "media",
    ) as allowed, mock.patch(
        "openai.OpenAI",
        side_effect=AssertionError("video audio reached OpenAI"),
    ) as provider:
        assert allowed
        with pytest.raises(
            video.VideoTranscriptionError,
            match="exact_media_approval_required",
        ):
            video.transcribe_video(
                file_name="memo.mp4",
                file_bytes=b"synthetic video",
                content_type="video/mp4",
            )
    provider.assert_not_called()


def test_background_cloud_audio_and_video_leave_jobs_unclaimed():
    with mock.patch.object(
        audio, "_TRANSCRIBE_ENGINE", audio._default_engine,
    ), mock.patch(
        "vault_analysis.claim_next_analysis_job",
        side_effect=AssertionError("queued private file was claimed"),
    ) as claim:
        audio_report = vault_audio_worker.drain_audio_transcription(
            vault_id="owner-vault", key=b"x" * 32,
        )
        video_report = vault_video_worker.drain_video_transcription(
            vault_id="owner-vault", key=b"x" * 32,
        )
    claim.assert_not_called()
    for report in (audio_report, video_report):
        assert report["processed"] == 0
        assert report["paused_reason"] == "exact_media_approval_required"


@pytest.mark.parametrize(
    "worker,stage,process_name",
    [
        (vault_audio_worker, "audio_transcription", "_process_one_audio_job"),
        (vault_video_worker, "video_transcription", "_process_one_video_job"),
    ],
)
def test_local_transcription_engine_keeps_worker_path(
    worker, stage, process_name,
):
    job = {
        "job_id": "synthetic-job", "file_id": "file-1",
        "stage": stage, "vault_id": "owner-vault",
    }
    with mock.patch.object(
        audio, "_TRANSCRIBE_ENGINE",
        lambda *_args: "synthetic local transcript",
    ), mock.patch(
        "vault_analysis.claim_next_analysis_job", return_value=job,
    ) as claim, mock.patch.object(
        worker, process_name, return_value=True,
    ) as process:
        report = (
            worker.drain_audio_transcription(
                vault_id="owner-vault", key=b"x" * 32,
            ) if worker is vault_audio_worker else
            worker.drain_video_transcription(
                vault_id="owner-vault", key=b"x" * 32,
            )
        )
    assert report["succeeded"] == 1
    assert report["failed"] == 0
    assert claim.call_args.kwargs == {"vault_id": "owner-vault"}
    process.assert_called_once()
