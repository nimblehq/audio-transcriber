"""HuggingFace access check: one line per gated model, outcome per plan C-1."""

from __future__ import annotations

import pytest

from backend.schemas import AccessOutcome, GatedModel, LineStatus
from backend.services import hf_access
from backend.services.hf_access import CallFailure, classify_exception

MODELS = [
    GatedModel(repo_id=f"org/model-{n}", display_name=f"Model {n}", page_url=f"https://huggingface.co/org/model-{n}")
    for n in (1, 2, 3)
]


def _statuses(result):
    return [line.status for line in result.models]


class TestNoToken:
    def test_empty_token_checks_nothing(self, fake_hf):
        result = hf_access.run_check("  ", MODELS)

        assert result.outcome is AccessOutcome.NO_TOKEN
        assert result.token.status is LineStatus.NOT_CHECKED
        assert _statuses(result) == [LineStatus.NOT_CHECKED] * 3
        assert fake_hf.calls == []


class TestAllGranted:
    def test_one_whoami_then_one_auth_check_per_model(self, fake_hf):
        """BR-8: checks the token and each model, and nothing else."""
        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.ALL_GRANTED
        assert fake_hf.calls == [
            ("whoami", "hf_abc"),
            ("auth_check", "org/model-1", "hf_abc"),
            ("auth_check", "org/model-2", "hf_abc"),
            ("auth_check", "org/model-3", "hf_abc"),
        ]

    def test_one_line_per_model_in_order(self, fake_hf):
        """BR-9: one token line and one line per gated model."""
        result = hf_access.run_check("hf_abc", MODELS)

        assert result.token.status is LineStatus.GRANTED
        assert [line.repo_id for line in result.models] == [m.repo_id for m in MODELS]
        assert [line.page_url for line in result.models] == [m.page_url for m in MODELS]
        assert _statuses(result) == [LineStatus.GRANTED] * 3

    def test_token_is_trimmed(self, fake_hf):
        """EC-1."""
        hf_access.run_check("  hf_abc \n", MODELS)
        assert fake_hf.calls[0] == ("whoami", "hf_abc")

    def test_token_facts(self, fake_hf):
        fake_hf.whoami_info = {
            "name": "jdoe",
            "auth": {"accessToken": {"role": "fineGrained", "fineGrained": {"canReadGatedRepos": False}}},
        }
        result = hf_access.run_check("hf_abc", MODELS)

        assert result.token.account == "jdoe"
        assert result.token.role == "fineGrained"
        assert result.token.can_read_gated_repos is False

    def test_unknown_gated_flag_is_none(self, fake_hf):
        """R-3: a missing or odd ``canReadGatedRepos`` is unknown, not false."""
        fake_hf.whoami_info = {"name": "jdoe", "auth": {"accessToken": {"role": "fineGrained", "fineGrained": {}}}}
        assert hf_access.run_check("hf_abc", MODELS).token.can_read_gated_repos is None

    def test_result_never_contains_the_token(self, fake_hf):
        assert "hf_abc" not in hf_access.run_check("hf_abc", MODELS).model_dump_json()


class TestInvalidToken:
    def test_token_missing_and_models_not_checked(self, fake_hf):
        """BR-11: an invalid token is a token problem; models are not checked."""
        fake_hf.whoami_failure = CallFailure("unauthorized")

        result = hf_access.run_check("hf_bad", MODELS)

        assert result.outcome is AccessOutcome.INVALID_TOKEN
        assert result.token.status is LineStatus.MISSING
        assert _statuses(result) == [LineStatus.NOT_CHECKED] * 3
        assert fake_hf.calls == [("whoami", "hf_bad")]


class TestActionNeeded:
    def test_two_of_three_granted(self, fake_hf):
        """EC-4."""
        fake_hf.repo_failures["org/model-2"] = CallFailure("gated")

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.ACTION_NEEDED
        assert _statuses(result) == [LineStatus.GRANTED, LineStatus.MISSING, LineStatus.GRANTED]

    def test_forbidden_is_missing(self, fake_hf):
        """EC-2: a fine-grained token without gated read gets 403 on every model."""
        for model in MODELS:
            fake_hf.repo_failures[model.repo_id] = CallFailure("forbidden")

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.ACTION_NEEDED
        assert result.token.status is LineStatus.GRANTED
        assert _statuses(result) == [LineStatus.MISSING] * 3

    def test_pending_review(self, fake_hf):
        """EC-8."""
        fake_hf.repo_failures["org/model-3"] = CallFailure("pending")

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.ACTION_NEEDED
        assert _statuses(result)[2] is LineStatus.PENDING


class TestStopOutcomes:
    @pytest.mark.parametrize(
        ("kind", "outcome"),
        [("unreachable", AccessOutcome.UNREACHABLE), ("rate_limited", AccessOutcome.RATE_LIMITED)],
    )
    def test_whoami_failure_marks_nothing_missing(self, fake_hf, kind, outcome):
        """EC-5, EC-6: no line is marked missing."""
        fake_hf.whoami_failure = CallFailure(kind)

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is outcome
        assert result.token.status is LineStatus.NOT_CHECKED
        assert _statuses(result) == [LineStatus.NOT_CHECKED] * 3
        assert result.detail is None

    def test_model_failure_stops_the_run(self, fake_hf):
        fake_hf.repo_failures["org/model-2"] = CallFailure("unreachable")

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.UNREACHABLE
        assert _statuses(result) == [LineStatus.GRANTED, LineStatus.NOT_CHECKED, LineStatus.NOT_CHECKED]
        assert len(fake_hf.calls) == 3  # whoami, model-1, model-2; model-3 never called

    def test_unrecognized_error_keeps_a_redacted_detail(self, fake_hf):
        """BR-14."""
        fake_hf.repo_failures["org/model-1"] = classify_exception(
            RuntimeError("boom with token hf_abcdefghijklmnopqrstuvwxyz0123")
        )

        result = hf_access.run_check("hf_abc", MODELS)

        assert result.outcome is AccessOutcome.ERROR
        assert result.detail is not None
        assert "boom" in result.detail
        assert "hf_abcdefghijklmnopqrstuvwxyz0123" not in result.detail
        assert _statuses(result) == [LineStatus.NOT_CHECKED] * 3


class _Response:
    def __init__(self, status_code: int) -> None:
        self.status_code = status_code


def _http_error(name: str, status: int, message: str = "") -> Exception:
    """Stand-in for a ``huggingface_hub`` HTTP error class of the given name."""
    error_type = type(name, (Exception,), {})
    error = error_type(message)
    error.response = _Response(status)
    return error


class TestClassifyException:
    def test_gated(self):
        assert classify_exception(_http_error("GatedRepoError", 403, "Cannot access gated repo")).kind == "gated"

    def test_gated_awaiting_review_is_pending(self):
        error = _http_error("GatedRepoError", 403, "Your request to access this repo is awaiting a review")
        assert classify_exception(error).kind == "pending"

    @pytest.mark.parametrize(
        ("status", "kind"), [(401, "unauthorized"), (403, "forbidden"), (429, "rate_limited"), (500, "error")]
    )
    def test_http_status(self, status, kind):
        assert classify_exception(_http_error("HfHubHTTPError", status)).kind == kind

    def test_connection_error_is_unreachable(self):
        assert classify_exception(ConnectionError("no route")).kind == "unreachable"

    def test_timeout_by_name_is_unreachable(self):
        assert classify_exception(type("ReadTimeout", (Exception,), {})("slow")).kind == "unreachable"

    def test_unknown_is_error_with_bounded_detail(self):
        failure = classify_exception(ValueError("x" * 1000))
        assert failure.kind == "error"
        assert len(failure.detail) <= 300
