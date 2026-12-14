from __future__ import annotations

import threading

import pytest

from backend.schemas import AccessOutcome, DownloadFailure, DownloadState, LineStatus
from backend.services import provisioning, service_config
from backend.services.hf_access import CallFailure


@pytest.fixture(autouse=True)
def _reset_state():
    provisioning._set_state(state=DownloadState.IDLE, progress=0, error=None, failure=None)
    yield
    provisioning._set_state(state=DownloadState.IDLE, progress=0, error=None, failure=None)


class TestSetToken:
    def test_stores_token_and_reports_diarization_available(self):
        status = provisioning.set_token("hf_secret")
        assert status.diarization_available is True
        assert service_config.load().hf_token == "hf_secret"

    def test_empty_token_disables_diarization(self):
        status = provisioning.set_token("")
        assert status.diarization_available is False


class TestRequiredRepos:
    def test_without_token_whisper_plus_default_align(self):
        """No token → no diarization repos, but the default align set (Thai) is
        still pre-fetched (token-independent)."""
        provisioning.set_token("")
        repos = provisioning.required_repos()
        assert repos == [
            "Systran/faster-whisper-large-v3",
            "airesearch/wav2vec2-large-xlsr-53-th",
        ]

    def test_empty_align_languages_only_whisper(self):
        cfg = service_config.load()
        cfg.hf_token = ""
        cfg.align_languages = []
        service_config.save(cfg)
        assert provisioning.required_repos() == ["Systran/faster-whisper-large-v3"]

    def test_default_align_languages_include_thai_repo(self):
        provisioning.set_token("")
        assert "airesearch/wav2vec2-large-xlsr-53-th" in provisioning.required_repos()

    def test_with_token_includes_diarization(self):
        provisioning.set_token("hf_secret")
        repos = provisioning.required_repos()
        assert "pyannote/speaker-diarization-3.1" in repos
        assert "pyannote/segmentation-3.0" in repos

    def test_with_token_includes_embedding_model(self):
        """speaker-diarization-3.1 loads this embedding model at runtime; it must
        be pre-fetched so diarization never downloads mid-transcription."""
        provisioning.set_token("hf_secret")
        assert "pyannote/wespeaker-voxceleb-resnet34-LM" in provisioning.required_repos()

    def test_with_token_includes_plda_model(self):
        """pyannote-audio 4.x loads its PLDA from this gated repo when the pipeline
        is instantiated; it must be pre-fetched so a missing access grant fails
        provisioning instead of silently dropping speakers mid-run (#150)."""
        provisioning.set_token("hf_secret")
        assert "pyannote/speaker-diarization-community-1" in provisioning.required_repos()

    def test_without_token_excludes_plda_model(self):
        provisioning.set_token("")
        assert "pyannote/speaker-diarization-community-1" not in provisioning.required_repos()


class TestDownload:
    def test_success_marks_provisioning_completed(self, monkeypatch):
        cfg = service_config.load()
        cfg.hf_token = ""
        cfg.align_languages = []
        service_config.save(cfg)
        calls = []
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: calls.append)

        provisioning._run_download()

        assert calls == ["Systran/faster-whisper-large-v3"]
        status = provisioning.status()
        assert status.download_state == DownloadState.COMPLETED
        assert status.download_progress == 100
        assert status.provisioning_completed is True
        assert provisioning.models_ready() is True

    def test_downloads_configured_align_model(self, monkeypatch):
        """The default align set (Thai) is fetched as part of provisioning so it
        never downloads lazily mid-transcription (#141)."""
        provisioning.set_token("")
        calls = []
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: calls.append)

        provisioning._run_download()

        assert "airesearch/wav2vec2-large-xlsr-53-th" in calls

    def test_failure_does_not_mark_completed(self, monkeypatch):
        """Offline/partial download (EC-4) must not read as complete."""
        provisioning.set_token("")

        def _boom():
            def _dl(repo):
                raise ConnectionError("offline")

            return _dl

        monkeypatch.setattr(provisioning, "_snapshot_downloader", _boom)

        provisioning._run_download()

        status = provisioning.status()
        assert status.download_state == DownloadState.FAILED
        assert "offline" in status.download_error
        assert status.provisioning_completed is False
        assert provisioning.models_ready() is False

    def test_start_download_runs_in_background(self, monkeypatch):
        provisioning.set_token("")
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: lambda repo: None)

        provisioning.start_download()
        thread = provisioning._thread
        assert thread is not None
        thread.join(timeout=5)

        assert provisioning.models_ready() is True


class TestModelsReadyDefault:
    def test_false_before_provisioning(self):
        assert provisioning.models_ready() is False


class TestProvisioningVersionGate:
    def test_completed_at_old_version_reads_not_ready(self):
        """An install provisioned before a required repo was added must re-provision."""
        cfg = service_config.load()
        cfg.provisioning_completed = True
        cfg.provisioning_version = provisioning.PROVISIONING_VERSION - 1
        service_config.save(cfg)

        assert provisioning.models_ready() is False

    def test_run_download_stamps_current_version(self, monkeypatch):
        provisioning.set_token("")
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: lambda repo: None)

        provisioning._run_download()

        cfg = service_config.load()
        assert cfg.provisioning_version == provisioning.PROVISIONING_VERSION
        assert provisioning.models_ready() is True

    def test_status_reports_not_completed_at_old_version(self):
        """/api/provisioning must agree with the upload gate: an install completed
        at an older schema version reads as not completed so the client re-runs setup."""
        cfg = service_config.load()
        cfg.provisioning_completed = True
        cfg.provisioning_version = provisioning.PROVISIONING_VERSION - 1
        service_config.save(cfg)

        st = provisioning.status()
        assert st.provisioning_completed is False
        assert st.models_present is False


GATED = [
    "pyannote/segmentation-3.0",
    "pyannote/speaker-diarization-3.1",
    "pyannote/speaker-diarization-community-1",
]


class TestDiarizationModels:
    def test_required_repos_derive_from_the_declaration(self):
        """BR-3: the download list comes from DIARIZATION_MODELS."""
        cfg = service_config.load()
        cfg.hf_token = "hf_secret"
        cfg.align_languages = []
        service_config.save(cfg)

        assert provisioning.required_repos() == ["Systran/faster-whisper-large-v3"] + [
            m.repo_id for m in provisioning.DIARIZATION_MODELS
        ]

    def test_gated_models_are_the_gated_subset_in_order(self):
        """The checklist lists exactly the gated models the app downloads."""
        gated = provisioning.gated_models()
        assert [m.repo_id for m in gated] == GATED
        assert gated[0].page_url == "https://huggingface.co/pyannote/segmentation-3.0"

    def test_public_embedding_model_is_downloaded_but_not_listed(self):
        provisioning.set_token("hf_secret")
        repo = "pyannote/wespeaker-voxceleb-resnet34-LM"
        assert repo in provisioning.required_repos()
        assert repo not in [m.repo_id for m in provisioning.gated_models()]

    def test_status_carries_the_setup_guide(self):
        """C-2: guide data is present with or without a token."""
        provisioning.set_token("")
        guide = provisioning.status().hf_setup
        assert guide.token_create_url == provisioning.HF_TOKEN_CREATE_URL
        assert [m.repo_id for m in guide.gated_models] == GATED


class TestCheckAccess:
    def test_checks_the_stored_token(self, fake_hf):
        provisioning.set_token("  hf_secret  ")

        result = provisioning.check_access()

        assert result.outcome is AccessOutcome.ALL_GRANTED
        assert fake_hf.calls[0] == ("whoami", "hf_secret")
        assert [c[1] for c in fake_hf.calls[1:]] == GATED

    def test_result_is_reported_in_status(self, fake_hf):
        provisioning.set_token("hf_secret")
        provisioning.check_access()

        status = provisioning.status()
        assert status.access_check is not None
        assert status.access_check.outcome is AccessOutcome.ALL_GRANTED
        assert status.access_check_running is False

    def test_set_token_clears_the_last_result(self, fake_hf):
        provisioning.set_token("hf_secret")
        provisioning.check_access()

        provisioning.set_token("hf_other")

        assert provisioning.status().access_check is None

    def test_second_check_while_running_is_refused(self, fake_hf):
        """EC-11: a second check does not wait and does not call HuggingFace."""
        provisioning.set_token("hf_secret")
        provisioning._check_lock.acquire()
        try:
            assert provisioning.status().access_check_running is True
            with pytest.raises(provisioning.CheckInProgress):
                provisioning.check_access()
        finally:
            provisioning._check_lock.release()
        assert fake_hf.calls == []

    def test_reuse_granted_skips_hugging_face(self, fake_hf):
        provisioning.set_token("hf_secret")
        provisioning.check_access()
        fake_hf.calls.clear()

        result = provisioning.check_access(reuse_granted=True)

        assert result.outcome is AccessOutcome.ALL_GRANTED
        assert fake_hf.calls == []

    def test_reuse_granted_rechecks_a_failed_result(self, fake_hf):
        provisioning.set_token("hf_secret")
        fake_hf.repo_failures[GATED[1]] = CallFailure("gated")
        provisioning.check_access()
        fake_hf.repo_failures.clear()
        fake_hf.calls.clear()

        result = provisioning.check_access(reuse_granted=True)

        assert result.outcome is AccessOutcome.ALL_GRANTED
        assert fake_hf.calls[0][0] == "whoami"


class TestDownloadGate:
    @pytest.fixture
    def downloads(self, monkeypatch):
        calls: list[str] = []
        monkeypatch.setattr(provisioning, "_snapshot_downloader", lambda: calls.append)
        cfg = service_config.load()
        cfg.align_languages = []
        service_config.save(cfg)
        return calls

    def test_all_granted_downloads(self, fake_hf, downloads):
        """BR-13: every line granted, so the download starts."""
        provisioning.set_token("hf_secret")

        provisioning._run_download()

        assert downloads[0] == "Systran/faster-whisper-large-v3"
        assert set(GATED) <= set(downloads)
        assert provisioning.status().download_state is DownloadState.COMPLETED

    def test_missing_model_downloads_nothing(self, fake_hf, downloads):
        """BR-13 / EC-4: any missing line stops the run before any download."""
        provisioning.set_token("hf_secret")
        fake_hf.repo_failures[GATED[2]] = CallFailure("gated")

        provisioning._run_download()

        assert downloads == []
        status = provisioning.status()
        assert status.download_state is DownloadState.FAILED
        assert status.download_failure is DownloadFailure.ACCESS
        assert status.download_error == provisioning.ACCESS_FAILURE_MESSAGE
        assert status.access_check.models[2].status is LineStatus.MISSING
        assert status.provisioning_completed is False

    def test_invalid_token_downloads_nothing(self, fake_hf, downloads):
        """EC-10: a revoked token at provisioning lands on the checklist."""
        provisioning.set_token("hf_revoked")
        fake_hf.whoami_failure = CallFailure("unauthorized")

        provisioning._run_download()

        assert downloads == []
        status = provisioning.status()
        assert status.download_failure is DownloadFailure.ACCESS
        assert status.access_check.outcome is AccessOutcome.INVALID_TOKEN

    def test_reuses_a_granted_check(self, fake_hf, downloads):
        provisioning.set_token("hf_secret")
        provisioning.check_access()
        fake_hf.calls.clear()

        provisioning._run_download()

        assert fake_hf.calls == []
        assert downloads

    def test_waits_for_a_running_check(self, fake_hf, downloads):
        provisioning.set_token("hf_secret")
        provisioning._check_lock.acquire()
        thread = threading.Thread(target=provisioning._run_download)
        thread.start()
        thread.join(timeout=0.2)
        assert thread.is_alive()
        assert downloads == []

        provisioning._check_lock.release()
        thread.join(timeout=5)

        assert not thread.is_alive()
        assert provisioning.status().download_state is DownloadState.COMPLETED

    def test_no_token_skips_the_check(self, fake_hf, downloads):
        """Whisper-only provisioning (skip) never calls HuggingFace."""
        provisioning.set_token("")

        provisioning._run_download()

        assert fake_hf.calls == []
        assert downloads == ["Systran/faster-whisper-large-v3"]

    def test_other_failure_is_marked_other(self, monkeypatch):
        provisioning.set_token("")

        def _boom():
            def _dl(repo):
                raise ConnectionError("offline")

            return _dl

        monkeypatch.setattr(provisioning, "_snapshot_downloader", _boom)

        provisioning._run_download()

        assert provisioning.status().download_failure is DownloadFailure.OTHER

    def test_other_failure_text_is_redacted(self, monkeypatch):
        """BR-14: a token embedded in third-party error text never reaches the client."""
        provisioning.set_token("")

        def _boom():
            def _dl(repo):
                raise RuntimeError("401 for hf_TESTTOKEN0123456789abcdef")

            return _dl

        monkeypatch.setattr(provisioning, "_snapshot_downloader", _boom)

        provisioning._run_download()

        error = provisioning.status().download_error
        assert "hf_TESTTOKEN0123456789abcdef" not in error
        assert "401" in error


class TestStartDownloadState:
    def test_reports_downloading_at_once(self, monkeypatch):
        """A restart never echoes the previous run's failure."""
        provisioning.set_token("")
        provisioning._set_state(state=DownloadState.FAILED, error="old", failure=DownloadFailure.ACCESS)
        gate = threading.Event()
        monkeypatch.setattr(provisioning, "_run_download", gate.wait)

        status = provisioning.start_download()
        gate.set()
        provisioning._thread.join(timeout=5)

        assert status.download_state is DownloadState.DOWNLOADING
        assert status.download_failure is None
