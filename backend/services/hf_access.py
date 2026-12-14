"""HuggingFace access check (guided-huggingface-setup BR-8..BR-14, plan TD-3).

One ``whoami`` call validates the token, then one ``auth-check`` call per gated
model checks the access grant. Nothing is downloaded. The result holds facts
only; the macOS app turns them into checklist copy (TD-5).

Every HuggingFace call goes through ``_hf_client()``, so tests never import
``huggingface_hub``. The real client turns any library or transport exception
into a ``CallFailure`` with a small, stable ``kind``.
"""

from __future__ import annotations

from collections.abc import Sequence
from datetime import UTC, datetime
from typing import Protocol

from backend.schemas import AccessCheck, AccessOutcome, GatedModel, LineStatus, ModelAccess, TokenCheck
from backend.services.logging_setup import redact_secrets

# Seconds per HuggingFace call. No retries: free accounts are rate-limited (R-4).
CALL_TIMEOUT = 10

# HuggingFace's message for a gate that needs a manual review (EC-8, R-5).
_PENDING_MARKER = "awaiting a review"

# Longest ``detail`` kept for an unrecognized error (BR-14).
_DETAIL_MAX = 300


class CallFailure(Exception):
    """A HuggingFace call failed. ``kind`` is one of: ``unauthorized``, ``gated``,
    ``pending``, ``forbidden``, ``rate_limited``, ``unreachable``, ``error``."""

    def __init__(self, kind: str, detail: str = "") -> None:
        super().__init__(f"{kind}: {detail}" if detail else kind)
        self.kind = kind
        self.detail = detail


class HFClient(Protocol):
    def whoami(self, token: str) -> dict: ...

    def auth_check(self, repo_id: str, token: str) -> None: ...


def classify_exception(exc: BaseException) -> CallFailure:
    """Map a ``huggingface_hub`` or transport exception to a ``CallFailure``.

    Works on class names and the HTTP status, so it handles both the real
    library classes and test stand-ins, and both ``requests`` and ``httpx``.
    """
    names = {cls.__name__ for cls in type(exc).__mro__}
    message = str(exc)
    status = getattr(getattr(exc, "response", None), "status_code", None)

    if "GatedRepoError" in names:
        return CallFailure("pending" if _PENDING_MARKER in message.lower() else "gated")
    if status == 401:
        return CallFailure("unauthorized")
    if status == 403:
        return CallFailure("forbidden")
    if status == 429:
        return CallFailure("rate_limited")
    if status is None and (
        isinstance(exc, (OSError, TimeoutError))
        or any("Timeout" in name or "Connect" in name or name == "NetworkError" for name in names)
    ):
        return CallFailure("unreachable")
    return CallFailure("error", _redacted_detail(message))


def _redacted_detail(message: str) -> str:
    text = redact_secrets(message.strip())
    return text if len(text) <= _DETAIL_MAX else text[: _DETAIL_MAX - 1] + "…"


class _HubClient:
    """Real client: the same endpoints as ``HfApi.whoami`` and ``HfApi.auth_check``
    (huggingface_hub 0.25+), called with an explicit timeout, which the library
    methods do not accept."""

    def __init__(self) -> None:
        from huggingface_hub import constants
        from huggingface_hub.utils import build_hf_headers, get_session, hf_raise_for_status

        self._endpoint = constants.ENDPOINT
        self._headers = build_hf_headers
        self._session = get_session
        self._raise = hf_raise_for_status

    def _get(self, path: str, token: str):
        try:
            response = self._session().get(
                f"{self._endpoint}{path}", headers=self._headers(token=token), timeout=CALL_TIMEOUT
            )
            self._raise(response)
            return response
        except CallFailure:
            raise
        except Exception as exc:  # noqa: BLE001 - every failure becomes a CallFailure
            raise classify_exception(exc) from exc

    def whoami(self, token: str) -> dict:
        return self._get("/api/whoami-v2", token).json()

    def auth_check(self, repo_id: str, token: str) -> None:
        self._get(f"/api/models/{repo_id}/auth-check", token)


def _hf_client() -> HFClient:
    """Seam patched by tests."""
    return _HubClient()


def _token_facts(info: dict) -> TokenCheck:
    access_token = (info.get("auth") or {}).get("accessToken") or {}
    fine_grained = access_token.get("fineGrained") or {}
    can_read = fine_grained.get("canReadGatedRepos")
    return TokenCheck(
        status=LineStatus.GRANTED,
        account=info.get("name"),
        role=access_token.get("role"),
        can_read_gated_repos=can_read if isinstance(can_read, bool) else None,
    )


def _model_line(model: GatedModel, status: LineStatus) -> ModelAccess:
    return ModelAccess(**model.model_dump(), status=status)


_STOP_OUTCOMES = {
    "unreachable": AccessOutcome.UNREACHABLE,
    "rate_limited": AccessOutcome.RATE_LIMITED,
    "error": AccessOutcome.ERROR,
}


def run_check(token: str, models: Sequence[GatedModel]) -> AccessCheck:
    """Check ``token`` and its access to each model. Downloads nothing (BR-8)."""
    token = token.strip()
    now = datetime.now(UTC)

    def not_checked_lines() -> list[ModelAccess]:
        return [_model_line(m, LineStatus.NOT_CHECKED) for m in models]

    if not token:
        return AccessCheck(
            outcome=AccessOutcome.NO_TOKEN,
            token=TokenCheck(status=LineStatus.NOT_CHECKED),
            models=not_checked_lines(),
            checked_at=now,
        )

    client = _hf_client()
    try:
        token_check = _token_facts(client.whoami(token))
    except CallFailure as failure:
        if failure.kind == "unauthorized":
            outcome, token_status = AccessOutcome.INVALID_TOKEN, LineStatus.MISSING
        else:
            outcome, token_status = _STOP_OUTCOMES.get(failure.kind, AccessOutcome.ERROR), LineStatus.NOT_CHECKED
        return AccessCheck(
            outcome=outcome,
            token=TokenCheck(status=token_status),
            models=not_checked_lines(),
            detail=(failure.detail or None) if outcome is AccessOutcome.ERROR else None,
            checked_at=now,
        )

    lines: list[ModelAccess] = []
    stop: AccessOutcome | None = None
    detail: str | None = None
    for model in models:
        if stop is not None:
            lines.append(_model_line(model, LineStatus.NOT_CHECKED))
            continue
        try:
            client.auth_check(model.repo_id, token)
            lines.append(_model_line(model, LineStatus.GRANTED))
        except CallFailure as failure:
            if failure.kind == "pending":
                lines.append(_model_line(model, LineStatus.PENDING))
            elif failure.kind in {"gated", "forbidden", "unauthorized"}:
                lines.append(_model_line(model, LineStatus.MISSING))
            else:
                stop = _STOP_OUTCOMES.get(failure.kind, AccessOutcome.ERROR)
                detail = (failure.detail or None) if stop is AccessOutcome.ERROR else None
                lines.append(_model_line(model, LineStatus.NOT_CHECKED))

    if stop is not None:
        outcome = stop
    elif all(line.status is LineStatus.GRANTED for line in lines):
        outcome = AccessOutcome.ALL_GRANTED
    else:
        outcome = AccessOutcome.ACTION_NEEDED
    return AccessCheck(outcome=outcome, token=token_check, models=lines, detail=detail, checked_at=now)
