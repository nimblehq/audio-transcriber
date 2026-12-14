"""First-run provisioning: HuggingFace token + ML model download (BR-8..BR-11).

Model downloads run in a background thread with coarse per-repo progress. The
persisted ``provisioning_completed`` flag is the source of truth for whether
models are present — a partial/failed download (EC-4) never sets it, so it can be
safely retried when connectivity returns.
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Callable
from dataclasses import dataclass

import config
from backend.schemas import (
    AccessCheck,
    AccessOutcome,
    DownloadFailure,
    DownloadState,
    GatedModel,
    HFSetupGuide,
    ProvisioningStatus,
)
from backend.services import align_models, hf_access, service_config
from backend.services.logging_setup import redact_secrets

logger = logging.getLogger(__name__)

# Bump when ``required_repos()`` gains (or drops) a model so already-provisioned
# installs re-provision instead of lazily downloading the addition mid-run.
#   v1: whisper (+ segmentation-3.0, speaker-diarization-3.1 when a token is set)
#   v2: also pre-fetch the wespeaker embedding model that speaker-diarization-3.1
#       loads at the diarization step — previously downloaded at runtime (70%),
#       stalling the job (see debug session macos-transcribe-stuck-70).
#   v3: also pre-fetch the HuggingFace alignment models for the configured
#       ``align_languages`` (default Thai) — previously downloaded lazily at the
#       align step (50%), looking like a hang (#141). Torch-native align models
#       (en/fr/de/es/it) are unaffected.
#   v4: also pre-fetch speaker-diarization-community-1, whose PLDA pyannote-audio
#       4.x loads whenever the diarization pipeline is instantiated. It is gated,
#       so a missing access grant previously surfaced only as a silent 403 at the
#       diarization step (all speakers UNKNOWN); now it fails provisioning (#150).
PROVISIONING_VERSION = 4


@dataclass(frozen=True)
class DiarizationModel:
    repo_id: str
    display_name: str
    gated: bool


# The one declaration of the diarization models (guided-huggingface-setup BR-3,
# plan TD-2). The download list, the access checklist and the guided steps all
# derive from it, so a model added here shows up everywhere with no other change.
DIARIZATION_MODELS: tuple[DiarizationModel, ...] = (
    DiarizationModel("pyannote/segmentation-3.0", "Segmentation 3.0", gated=True),
    DiarizationModel("pyannote/speaker-diarization-3.1", "Speaker diarization 3.1", gated=True),
    # Embedding model referenced by speaker-diarization-3.1's config and loaded
    # when the pipeline is instantiated. Not fetching it here made the bundled
    # service download it lazily at the diarization step (70%), over plain HTTP
    # into the isolated bundle cache, with no timeout — hanging the job.
    # Pre-fetch it so diarization runs entirely offline. Public, so never on
    # the checklist.
    DiarizationModel("pyannote/wespeaker-voxceleb-resnet34-LM", "WeSpeaker embedding", gated=False),
    # PLDA model pyannote-audio 4.x loads (plda/ subfolder) when the pipeline is
    # instantiated; speaker-diarization-3.1's config does not override it. Gated —
    # pre-fetching it here surfaces a missing access grant in the setup wizard
    # instead of a silent mid-run 403 (#150).
    DiarizationModel("pyannote/speaker-diarization-community-1", "Speaker diarization community-1", gated=True),
)

# Token-creation page with the classic Read type pre-selected (plan TD-7).
HF_TOKEN_CREATE_URL = "https://huggingface.co/settings/tokens/new?tokenType=read"

# Plain-language download error when access is incomplete (BR-14, plan TD-4).
ACCESS_FAILURE_MESSAGE = "HuggingFace access is incomplete: the token or a model's conditions need attention."


def model_page_url(repo_id: str) -> str:
    return f"https://huggingface.co/{repo_id}"


def gated_models() -> list[GatedModel]:
    """The gated diarization models, in declaration order (BR-2, BR-3)."""
    return [
        GatedModel(repo_id=m.repo_id, display_name=m.display_name, page_url=model_page_url(m.repo_id))
        for m in DIARIZATION_MODELS
        if m.gated
    ]


_lock = threading.Lock()
_state: dict = {"state": DownloadState.IDLE, "progress": 0, "error": None, "failure": None}
_thread: threading.Thread | None = None

# Single-flight guard for the access check (EC-11, plan TD-3). Held while a
# check calls HuggingFace; the route refuses at once, the download thread waits.
_check_lock = threading.Lock()
# Last check result, keyed to the token it checked: ``(token, result)``.
_last_check: tuple[str, AccessCheck] | None = None


class CheckInProgress(Exception):
    """An access check is already running."""


def _set_state(**kwargs) -> None:
    with _lock:
        _state.update(kwargs)


def _get_state() -> dict:
    with _lock:
        return dict(_state)


def _whisper_repo(model: str) -> str:
    """WhisperX loads faster-whisper CT2 weights from the Systran mirror."""
    return f"Systran/faster-whisper-{model}"


def required_repos() -> list[str]:
    """Repos needed for provisioning to be complete.

    The whisper model is always required. Diarization repos are only required
    when a token is configured; without one, diarization is disabled (BR-10) and
    provisioning completes with the transcription model alone. The alignment repos
    for the configured ``align_languages`` are always required (token-independent):
    pre-fetching them keeps the align step from downloading lazily mid-transcription
    (#141).
    """
    cfg = service_config.load()
    repos = [_whisper_repo(cfg.whisper_model)]
    if cfg.hf_token:
        repos += [m.repo_id for m in DIARIZATION_MODELS]
    # HF alignment models for the configured languages (torch-native and unknown
    # codes contribute nothing). Deduped against the list already assembled so a
    # repo is never counted twice in the download progress.
    for repo in align_models.align_repos_for(cfg.align_languages):
        if repo not in repos:
            repos.append(repo)
    return repos


def _snapshot_downloader() -> Callable[[str], None]:
    """Return a ``(repo_id) -> None`` downloader. Isolated so tests can patch it
    without importing huggingface_hub (absent in the lightweight CI env)."""
    from huggingface_hub import snapshot_download

    token = config.current_hf_token() or None

    def _download(repo_id: str) -> None:
        snapshot_download(repo_id=repo_id, token=token)

    return _download


def _stored_token() -> str:
    return service_config.load().hf_token.strip()


def _last_result_for(token: str) -> AccessCheck | None:
    with _lock:
        if _last_check is not None and _last_check[0] == token:
            return _last_check[1]
    return None


def check_access(*, wait: bool = False, reuse_granted: bool = False) -> AccessCheck:
    """Check the stored token and each gated model; download nothing (BR-8).

    Without ``wait``, raise ``CheckInProgress`` at once when a check is running
    (EC-11). With ``reuse_granted``, return the last ``all_granted`` result for the
    same token instead of calling HuggingFace again (R-4).
    """
    global _last_check
    if not _check_lock.acquire(blocking=wait):
        raise CheckInProgress
    try:
        token = _stored_token()
        if reuse_granted:
            last = _last_result_for(token)
            if last is not None and last.outcome is AccessOutcome.ALL_GRANTED:
                return last
        result = hf_access.run_check(token, gated_models())
        with _lock:
            _last_check = (token, result)
        return result
    finally:
        _check_lock.release()


def _run_download() -> None:
    try:
        _set_state(state=DownloadState.DOWNLOADING, progress=0, error=None, failure=None)
        # BR-13 / TD-4: with a token, check access before downloading anything,
        # Whisper included. Any gap ends the run without a download.
        if _stored_token():
            check = check_access(wait=True, reuse_granted=True)
            if check.outcome is not AccessOutcome.ALL_GRANTED:
                logger.warning("Provisioning stopped: HuggingFace access check returned %s", check.outcome.value)
                _set_state(state=DownloadState.FAILED, error=ACCESS_FAILURE_MESSAGE, failure=DownloadFailure.ACCESS)
                return
        repos = required_repos()
        download = _snapshot_downloader()
        for index, repo in enumerate(repos):
            logger.info("Provisioning: downloading %s", repo)
            download(repo)
            _set_state(progress=int((index + 1) / len(repos) * 100))

        cfg = service_config.load()
        cfg.provisioning_completed = True
        cfg.provisioning_version = PROVISIONING_VERSION
        service_config.save(cfg)
        _set_state(state=DownloadState.COMPLETED, progress=100)
        logger.info("Provisioning complete")
    except Exception as exc:  # noqa: BLE001 - surfaced to the client via status
        logger.exception("Model download failed")
        # BR-14: never surface a secret from third-party error text.
        _set_state(state=DownloadState.FAILED, error=redact_secrets(str(exc)), failure=DownloadFailure.OTHER)


def start_download() -> ProvisioningStatus:
    """Kick off a background model download if one is not already running."""
    global _thread
    with _lock:
        already_running = _thread is not None and _thread.is_alive()
    if not already_running:
        # Report the new run at once, so the response never shows the previous
        # run's failed state (and a stale checklist) before the thread starts.
        _set_state(state=DownloadState.DOWNLOADING, progress=0, error=None, failure=None)
        thread = threading.Thread(target=_run_download, name="model-download", daemon=True)
        with _lock:
            _thread = thread
        thread.start()
    return status()


def models_ready() -> bool:
    """Whether required models are present.

    A completed provisioning at an older schema version (before a required repo
    was added) reads as NOT ready, so already-provisioned installs re-provision
    to fetch the additions rather than downloading them lazily mid-transcription.
    """
    cfg = service_config.load()
    return cfg.provisioning_completed and cfg.provisioning_version >= PROVISIONING_VERSION


def set_token(token: str) -> ProvisioningStatus:
    """Store the HuggingFace token locally (BR-8). Empty disables diarization.

    Clears the last access check: it belonged to the previous token.
    """
    global _last_check
    cfg = service_config.load()
    cfg.hf_token = token.strip()
    service_config.save(cfg)
    with _lock:
        _last_check = None
    return status()


def status() -> ProvisioningStatus:
    cfg = service_config.load()
    st = _get_state()
    # Report readiness via models_ready() (version-gated), not the raw flag, so
    # /api/provisioning agrees with /api/health and the upload gate. Otherwise an
    # install completed at an older schema version would read as completed here —
    # routing the client past the setup wizard — while every upload 503s.
    ready = models_ready()
    return ProvisioningStatus(
        provisioning_completed=ready,
        models_present=ready,
        whisper_model=cfg.whisper_model,
        diarization_available=bool(cfg.hf_token),
        download_state=st["state"],
        download_progress=st["progress"],
        download_error=st["error"],
        download_failure=st["failure"] if st["state"] is DownloadState.FAILED else None,
        hf_setup=HFSetupGuide(token_create_url=HF_TOKEN_CREATE_URL, gated_models=gated_models()),
        access_check=_last_result_for(cfg.hf_token.strip()),
        access_check_running=_check_lock.locked(),
    )
