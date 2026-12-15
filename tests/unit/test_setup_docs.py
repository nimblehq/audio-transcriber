"""The written HuggingFace setup steps match the app (guided-huggingface-setup BR-23, EC-9).

The app's model list and token link live in ``backend.services.provisioning``;
these tests fail when the docs drift from them.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from backend.services import provisioning

ROOT = Path(__file__).resolve().parents[2]
SETUP_DOCS = ["README.md", ".env.example", "transcriber.py"]
MODEL_URLS = [m.page_url for m in provisioning.gated_models()]


def _read(name: str) -> str:
    return (ROOT / name).read_text(encoding="utf-8")


def _huggingface_section() -> str:
    match = re.search(r"^### Step \d+: [^\n]*HuggingFace.*?(?=^#{2,3} )", _read("README.md"), re.MULTILINE | re.DOTALL)
    assert match, "README.md has no HuggingFace setup step"
    return match.group()


def test_readme_steps_follow_the_app_order():
    section = _huggingface_section()
    landmarks = ["https://huggingface.co/join", *MODEL_URLS, provisioning.HF_TOKEN_CREATE_URL, "HF_TOKEN="]
    positions = [section.find(landmark) for landmark in landmarks]
    assert -1 not in positions, f"missing: {landmarks[positions.index(-1)]}"
    assert positions == sorted(positions)


@pytest.mark.parametrize("name", ["README.md", "transcriber.py"])
def test_docs_link_exactly_the_gated_models(name):
    linked = re.findall(r"https://huggingface\.co/pyannote/[\w.-]+", _read(name))
    assert linked == MODEL_URLS


@pytest.mark.parametrize("name", SETUP_DOCS)
def test_docs_link_only_the_prefilled_token_page(name):
    links = re.findall(r"https://huggingface\.co/settings/tokens[^\s)>\"]*", _read(name))
    assert links
    assert set(links) == {provisioning.HF_TOKEN_CREATE_URL}


@pytest.mark.parametrize("text", ["company or university", "website or use case", "Approval is instant"])
def test_readme_explains_the_model_form(text):
    assert text in _huggingface_section()


@pytest.mark.parametrize("pitfall", ["Wrong token type", "Different account"])
def test_readme_covers_known_pitfalls(pitfall):
    assert pitfall in _huggingface_section()


def test_readme_offers_the_macos_app_before_the_source_install():
    readme = _read("README.md")
    download = readme.find("https://github.com/nimblehq/audio-transcriber/releases/latest")
    assert 0 <= download < readme.index("make setup")
