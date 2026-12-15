# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- macOS Settings: set up or fix speaker identification with the same guided steps and access checklist as the setup wizard. With a stored token, Settings checks it at once and flags only what is missing, such as a model added by an update or a revoked token, instead of a raw error. A meeting whose speaker detection failed offers "Check HuggingFace access".
- macOS setup wizard: when a HuggingFace access check fails, the checklist shows tips that match the cause: wrong token type, a token from a different account (named), an incomplete paste, or an expired or deleted token. When HuggingFace can't be reached or limits requests, the checklist says so, keeps the token, and marks no model as missing. A model waiting for manual approval says so, and setup can be skipped and finished later.
- macOS setup wizard: a guided HuggingFace setup. It opens on a short intro, then walks through four numbered steps (create or sign in to an account, accept each model's conditions, create a Read token, paste it), each with buttons to the right HuggingFace page and an annotated screenshot. "Skip for now" on every step explains that all speakers will show as one and that speaker identification can be set up later in Settings.
- macOS setup wizard: after you paste a HuggingFace token, a checklist shows whether the token works and whether you have access to each required diarization model, with a button to each missing model's page and "Check again". The diarization model download starts only when every line passes, so a missing model's conditions no longer surface as a raw "gated repo" error after a long download.
- "What's new" panel that appears on first load after the running version changes, listing the changes between the version you last ran and the current one, grouped Added / Changed / Fixed. It is sourced from this changelog; a version label in the footer reopens it on demand.

### Changed

- README: the HuggingFace setup now has the same steps, order, model links and Read token link as the macOS app, plus fixes for common token problems. A new section covers downloading and opening the macOS app. The setup notes in `.env.example` and `transcriber.py` match.

### Fixed

- Pre-download the gated `pyannote/speaker-diarization-community-1` model (the PLDA that pyannote-audio 4.x loads for every diarization) during first-run provisioning. Before, it downloaded at the diarization step; when the HuggingFace account had not accepted its conditions, diarization failed silently and every speaker showed as Unknown. A missing access grant now fails provisioning with the gated-repo message, and existing installs re-provision once to fetch it.
- When speaker detection fails or times out, the meeting now records the reason, and the web and macOS apps show a notice with the reason and a re-run action, instead of only a single "Unknown" speaker.
- Pre-download the HuggingFace alignment models for the configured languages (Thai by default) during first-run provisioning, so they no longer download lazily at the align step (50%) mid-transcription — which was indistinguishable from a hang. Torch-native languages (English, French, German, Spanish, Italian) were already unaffected. The alignment-stage watchdog remains the safety net for any language left unprovisioned.

### Security

- Redact secret-shaped tokens (at minimum HuggingFace `hf_...` tokens) from `service.log`, the raw child `service-stderr.log` tee, and `app.log` before they are written, so the shareable **Export Diagnostics…** bundle cannot leak a credential embedded in third-party output (e.g. a token surfaced in a dependency's traceback).

## [1.2.0] - 2026-05-08

### Added

- Audio-based emotional intelligence pipeline (opt-in per meeting): speech emotion recognition, prosodic feature extraction, and interaction pattern detection (interruptions, hesitations, single-speaker dominance).
- Audio analysis context surfaced to LLM prompts so meeting analysis weighs tone, energy, and interaction dynamics alongside the transcript.
- In-app surfacing of audio insights: inline emotion / prosody / word-tone-mismatch / interaction indicators on each transcript segment, plus a per-meeting Overview tab with an energy trajectory chart and per-speaker interruption summary.
- Audio preprocessing for uploaded recordings (high-pass filter, noise reduction, loudness normalization).
- Per-meeting context field that feeds into the analysis prompt.
- Speakers sidebar listing unidentified speakers for fast renaming.
- Sticky audio player while scrolling the transcript.
- Cancel an in-flight transcription from the UI.
- Recover stuck PROCESSING meetings on app startup.
- Thai language alignment support.
- Prototype Scope analysis template.
- Test framework: pytest with unit, integration, and E2E suites; Ruff linting and formatting; GitHub Actions CI.

### Changed

- Migrated from Gitflow to trunk-based development. `main` is now the single long-lived branch; `develop` has been retired. CI runs on `main` only and squash-merge is the sole allowed merge method. See `CLAUDE.md` for the full workflow.
- Renaming a segment's speaker now reuses an existing speaker id when the name matches, instead of creating duplicates.
- Refined and clarified the meeting analysis templates.
- Switched the development tooling to the Argus Claude plugin.

### Fixed

- Auto-scroll no longer fights manual scrolling during playback.
- Pass language to `whisperx.load_model()` so the tokenizer is initialized correctly.
- Add missing `soundfile` dependency.

## [1.1.0] - 2026-02-26

### Added

- Web UI for transcription and meeting analysis: upload, progress tracking, synced transcripts, speaker renaming, and LLM prompt generation from analysis templates.
- Browser desktop notifications when transcription completes.

### Changed

- Rewrote "Getting Started" in the README for non-technical users.

### Fixed

- Notification permission request not triggering on first use.

## [1.0.0] - 2026-02-26

### Added

- Initial release: command-line transcription with WhisperX and PyAnnote speaker diarization.
- `.env` file support for persistent `HF_TOKEN` configuration via `python-dotenv`.
- Skip alignment for languages without wav2vec2 support.
- README with virtual environment setup instructions.
