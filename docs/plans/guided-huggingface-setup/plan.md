# Technical Plan: Guided HuggingFace Setup

**Spec**: [guided-huggingface-setup.md](../../specs/guided-huggingface-setup.md)
**Date**: 2026-12-11

## Summary

The bundled service owns the HuggingFace access check. It validates the token with one `whoami` call, then calls `auth_check` once per gated model, and returns facts only. The macOS Kit turns those facts into checklist lines, tips and copy. One SwiftUI flow (guided steps, then checklist) serves both the setup wizard and Settings. The download thread runs the same check before it fetches anything, so a missing grant stops provisioning for both new and existing users. The main risk: OQ-5 is still open, and the token-page pre-fill (`tokenType=read`) and the `canReadGatedRepos` field are not documented by HuggingFace.

## Scope

**Covers**: The whole spec.

| Story | Title | Size |
|-------|-------|------|
| #158 | As an End User, I can paste my HuggingFace token and see a checklist of my access to each required model | L |
| #159 | As an End User, I can follow a guided HuggingFace setup in the wizard | M |
| #160 | As an End User, I can see a tip that matches why my access check failed | M |
| #161 | As an End User, I can set up or fix diarization from Settings | M |
| #132 | Update all documentation to reflect the macOS app setup (HuggingFace section) | S |

**Excluded**:

- A README check command such as `make check-hf` - OQ-6 is open, and #132 already excludes it.
- The web SPA - outside the spec (OQ-7).
- Sign in with HuggingFace (OAuth) - OQ-1, deferred.
- The other parts of #132 (non-HuggingFace README sections) - they are not governed by this spec; #132 handles them under its own checklist.

**Open Questions**:

| # | Status | Effect on this plan |
|---|--------|---------------------|
| OQ-1 | Open (deferred) | No effect. C-1 keeps the token as the only credential, so OAuth can later replace how the token is obtained. |
| OQ-5 | Resolved | Confirmed by the maintainer before #158 started: the service runs the check (TD-1). |
| OQ-6 | Open | Excluded from scope. |
| OQ-4 | Resolved | Shapes TD-7: the pre-filled link targets a classic Read token. |

## Existing Code Surveyed

- **Backend**: grep - Serena is not enabled in `.argus/config.yml`.
- **Findings**:
  - `backend/services/provisioning.py` - `required_repos()` hard-codes the four pyannote repos (three gated, one public) when a token is set. `_run_download()` downloads them in a daemon thread and stores the raw exception text in `download_error`. `set_token()` stores any string without validation. `PROVISIONING_VERSION = 4`; a bump re-routes existing users to the setup wizard. The feature adds the pre-download access check here and moves the model list to one declaration.
  - `backend/routers/service.py` - `GET /api/provisioning`, `POST /api/provisioning/token`, `POST /api/provisioning/models`, all `async def` calling sync code. The feature adds one route, which must not run on the event loop (TD-3).
  - `backend/schemas.py` - `ProvisioningStatus`, `TokenUpdate`, `ServiceConfig.hf_token`, `MeetingMetadata.diarization_error` (#150). The feature extends `ProvisioningStatus`; `MeetingMetadata` is unchanged.
  - `backend/services/transcriber.py` - `_diarize_and_assign()` degrades to no speakers on any diarization error and stores a redacted one-line reason (`_diarization_failure_reason`). Unchanged: with every repo cached, huggingface_hub serves cached files when a revoked token gets a 401, so diarization rarely fails for access reasons (R-8).
  - `backend/services/logging_setup.py` - `redact_secrets` (#139). Reused for every error detail the check returns.
  - `requirements.txt` - `huggingface_hub>=0.24.0`. `auth_check` needs 0.25.0.
  - `macos/Sources/MeetingTranscriberKit/Provisioning/ProvisioningController.swift` - `SetupPhase` (`enteringToken`, `downloading`, `failed`, `completed`) and the submit / refresh / retry / continue-without-diarization actions. Unchanged; `HuggingFaceSetupModel` reads `ProvisioningStatus` directly (TD-6).
  - `macos/Sources/MeetingTranscriberKit/Settings/SettingsTokenModel.swift` - composes `ProvisioningController` for Settings (#104). The feature makes Settings host the shared flow.
  - `macos/Sources/MeetingTranscriberApp/Views/SetupWizardView.swift`, `SettingsView.swift` - token field, progress, failure. Replaced by the shared flow.
  - `macos/Sources/MeetingTranscriberApp/AppState.swift` - routes to `.setup` whenever `provisioning_completed` is false, including after a version bump.
  - `macos/Sources/MeetingTranscriberApp/Views/TranscriptContainerView.swift` - `DiarizationFailedNotice` shows `diarization_error` with "Transcribe Again".
  - `macos/Sources/MeetingTranscriberKit/Logging/SecretRedaction.swift` - Swift-side `hf_` masking.
  - `macos/scripts/build_app.sh` - assembles the `.app` by hand; the app target has no SwiftPM resources.
  - `macos/scripts/stub_service.py` - fake provisioning endpoints for `MeetingTranscriberIntegrationTests`.
  - `README.md` Step 4 - HuggingFace steps in a different order (token before conditions), plain token link.
- **Overlaps**: `DiarizationFailedNotice` (#150) already surfaces runtime diarization failures; #161 extends it instead of adding a second path. `continueWithoutDiarization()` already implements skip (BR-17); #159 reuses it.

## Conventions Check

| Layer | Convention | Status |
|-------|------------|--------|
| 2 | Swift: no workflow logic in Swift, all through the service HTTP API | Complies - the check, its classification and the download gate run in the service (TD-1, TD-4). Kit only maps facts to copy (TD-5). |
| 2 | Swift: testable logic in `MeetingTranscriberKit`, thin SwiftUI shell in `MeetingTranscriberApp` | Complies - state machine and presentation in Kit, views in App (TD-6). |
| 2 | Python: heavy deps imported lazily, behind a seam tests can patch | Complies - `huggingface_hub` is imported inside the HF client seam, like `_snapshot_downloader` (TD-3). |
| 2 | Python: Pydantic models, `str, Enum` for serialized enums | Complies - all new shapes in C-1 and C-2. |
| 2 | Secrets redacted in logs, UI and diagnostics (#139) | Complies - every `detail` passes `redact_secrets`; the token is never echoed in any response. |
| 2 | Swift file headers cite spec and plan paths | Complies - new files cite this plan. |
| Project | Privacy: no data sent to external services | Complies - the check sends only the user's token to HuggingFace, which provisioning already does. No audio or meeting data. |

Layer 3 (`conventions_source`) is not set, `.argus/conventions.md` has no rules, and there is no `.argus/guardrails.md`.

## Technical Decisions

### TD-1: The access check runs in the bundled service

- **Context**: OQ-5 asks where the check runs. The model list (BR-3), the stored token and `huggingface_hub` all live in the service.
- **Decision**: The service runs the check and exposes it over HTTP (C-1). The macOS app never calls HuggingFace directly. Raise the floor to `huggingface_hub>=0.25.0` for `auth_check`.
- **Alternatives considered**: Native Swift calls to `/api/whoami-v2` and `/api/models/{repo}/auth-check` - rejected: it breaks the "no workflow logic in Swift" convention, duplicates the model list across languages (breaks BR-3), and needs the token on the Swift side.
- **Stories**: #158, #160, #161

### TD-2: One declaration of the diarization models

- **Context**: BR-3 and EC-9 require the checklist, the guided steps and the README to list exactly the gated models the app downloads.
- **Decision**: Declare the diarization models once in `backend/services/provisioning.py` as `DIARIZATION_MODELS`, each with `repo_id`, `display_name` and `gated`. `required_repos()` derives its diarization repos from it. The checklist, the guided steps (through C-2) and the README guard test use its gated subset. `pyannote/wespeaker-voxceleb-resnet34-LM` is public (`gated: false`), so it is downloaded but never shown.
- **Alternatives considered**: A separate list for the checklist - rejected: it drifts, which is exactly what BR-3 forbids. Querying the Hub for each repo's `gated` flag at runtime - rejected: one more call per repo against rate limits, and it fails offline.
- **Stories**: #158, #159, #161, #132

### TD-3: Check algorithm: one `whoami`, then one `auth_check` per gated model

- **Context**: BR-8 forbids downloading weights. `auth_check` alone cannot tell an invalid token from a missing repo (huggingface_hub 0.25 raises `RepositoryNotFoundError` for both). `whoami` has a strict, unpublished rate limit.
- **Decision**:
  1. Trim the stored token (EC-1; `set_token` already strips).
  2. Call `whoami` once. A 401 means the token is invalid (BR-11): every model line is `not_checked`. Success gives the account name, the token role, and for fine-grained tokens `canReadGatedRepos`.
  3. Call `auth_check` per gated model, in declaration order, with no retries and a 10-second timeout per call. Map errors by the table in C-1.
  4. Run off the event loop: the route is a plain `def`, so FastAPI runs it in its threadpool. One in-process lock guards the check. C-1 takes it without waiting; if it is held, C-1 returns `409` at once (EC-11). The download thread (TD-4) waits for it, then reuses the result if it is `all_granted` for the same token.
  5. Keep the last result in memory, keyed to the current token. `set_token` clears it.
  - All HuggingFace calls go through one seam (`_hf_client()`), so tests never import `huggingface_hub`.
- **Alternatives considered**: `HEAD` on a resolve URL - rejected: depends on a file name per repo. Calling `auth_check` without `whoami` - rejected: cannot satisfy BR-11 or name the account (EC-3).
- **Stories**: #158, #160

### TD-4: The download thread runs the check first and refuses to download on any gap

- **Context**: BR-13 forbids starting the diarization download unless every line is granted. BR-19 and EC-9 need existing users whose provisioning re-runs to land on the checklist, not on a raw error.
- **Decision**: When a token is set, `_run_download()` runs the access check before it downloads any repo, including Whisper. If the last result for the same token is `all_granted`, it reuses it instead of calling HuggingFace again. Any other outcome ends the run as `failed` with `download_failure: "access"`, the result in `access_check` (C-2), and a plain-language `download_error` ("HuggingFace access is incomplete: the token or a model's conditions need attention."), never raw HuggingFace text (BR-14). No repo is downloaded. The client also starts the download only on `all_granted`; the server gate is the guarantee.
- **Alternatives considered**: Client-side gate only - rejected: an existing user's re-provision (version bump) would bypass it. Download Whisper first, then check - rejected: the user waits for a large download and still ends on a failure.
- **Stories**: #158, #161

### TD-5: The service returns facts; Kit owns wording, tips and their order

- **Context**: BR-10, BR-14 and BR-21 are copy and ordering rules. #160 adds tips without changing what the service knows.
- **Decision**: C-1 returns statuses, the account name, the token role, `can_read_gated_repos` and a redacted `detail`. It returns no user-facing sentences. A Kit type (`AccessChecklistPresentation`) maps a result to lines, the per-line fix text, the ordered tips and the summary. #158 defines the full C-1 shape, including the fields only #160 reads, so #160 changes Kit and views only.
- **Alternatives considered**: Tips computed in the service - rejected: copy in two languages and two places. Adding fields in #160 - rejected: a second schema change on the same contract while #159 is in flight.
- **Stories**: #158, #160

### TD-6: One shared setup flow, hosted by the wizard and by Settings

- **Context**: BR-18 requires the same steps and checklist in both places. Today the wizard and Settings each have their own token form.
- **Decision**: Kit gets one state machine (`HuggingFaceSetupModel`, built on `APIClient`) with the phases in State Transitions below. It reads `ProvisioningStatus` directly, so the existing `SetupPhase` enum stays unchanged and `SettingsTokenModel` keeps compiling until #161 replaces it. App gets one view (`HuggingFaceSetupFlow`) made of a steps view and a checklist view in separate files. `SetupWizardView` and `SettingsView` host it and only differ in their chrome and in what "done" and "skip" do. `SettingsTokenModel` keeps only the idle / remove-token state and delegates the rest.
- **Alternatives considered**: Copy the checklist into Settings - rejected: BR-18 and double maintenance.
- **Stories**: #158 (model and checklist view), #159 (steps view), #160 (tips in the checklist view), #161 (Settings host)

### TD-7: Token link pre-fills the Read type; the name is a copy hint

- **Context**: BR-6 asks for a pre-filled Read type and name. Research found that `https://huggingface.co/settings/tokens/new?tokenType=read` selects the classic Read type (undocumented, used by other projects). HuggingFace has no name parameter.
- **Decision**: The token step opens that URL and shows the name to type ("Blah") with a copy button. The URL lives once in the service next to `DIARIZATION_MODELS` and reaches the app through C-2, so the README guard test checks the same string. The spec's BR-6 is updated in this plan's PR, approved by the maintainer (see Deviations).
- **Alternatives considered**: The documented fine-grained preset (`?preset=read-only`) - rejected: OQ-4 chose a classic Read token, and fine-grained gated access is the main silent failure.
- **Stories**: #159, #132

### TD-8: Diarization failure notices offer an access check, with no new meeting field

- **Context**: EC-10 and BR-19 cover tokens that break after setup. Provisioning pre-fetches every repo, and huggingface_hub serves cached files when the token is revoked, so a revoked token rarely makes diarization fail. It fails only for a file that is not cached.
- **Decision**: EC-10 is met mainly by the provisioning gate (TD-4). As a safety net, the macOS `DiarizationFailedNotice` offers "Check HuggingFace access" whenever `diarization_error` is set and a token is stored. It opens Settings on the flow, which runs C-1 and flags whatever is wrong. The service and `MeetingMetadata` do not change.
- **Alternatives considered**: A `diarization_error_kind` field classified from the exception - rejected: it would almost never fire with cached models, and C-1 already classifies the cause. Parsing `diarization_error` text in Swift - rejected: fragile.
- **Plan-level because**: it replaces a contract (a new meeting field) that the first draft shared between the service and the app.
- **Stories**: #161

## Data Model

### Existing Entities

#### ServiceConfig (`Application Support/config.json`)

| Field | Type | Feature use |
|-------|------|-------------|
| `hf_token` | str | Read by the check (TD-3). Written by `POST /api/provisioning/token`, unchanged. |
| `provisioning_completed`, `provisioning_version` | bool, int | Read by `AppState` to route existing users into the flow (EC-9). Unchanged. |

### New Entities and Fields

#### DiarizationModel (`provisioning.DIARIZATION_MODELS`, code constant)

| Field | Type | Required | Notes |
|-------|------|----------|-------|
| `repo_id` | str | Yes | e.g. `pyannote/segmentation-3.0` |
| `display_name` | str | Yes | Shown on the steps and checklist |
| `gated` | bool | Yes | `true` for segmentation-3.0, speaker-diarization-3.1, speaker-diarization-community-1; `false` for wespeaker |

#### AccessCheck (in memory in `provisioning`, not persisted)

| Field | Type | Required | Notes |
|-------|------|----------|-------|
| `outcome` | `AccessOutcome` | Yes | See Derived Fields |
| `token` | `TokenCheck` | Yes | `status`, `account`, `role`, `can_read_gated_repos` |
| `models` | list[`ModelAccess`] | Yes | One per gated model, declaration order |
| `detail` | str \| None | No | Redacted error text; only for `error` |
| `checked_at` | datetime | Yes | UTC |

`LineStatus`: `granted`, `missing`, `pending`, `not_checked`. The token line uses `granted`, `missing`, `not_checked`.

**Validation rules**:

- The token is trimmed before it is stored or checked (EC-1).
- No response ever contains the token. `detail` always passes `redact_secrets` (BR-14).

### Migrations

No migration needed. `AccessCheck` is in memory, because results go stale and are cheap to recompute. No persisted file changes shape. `PROVISIONING_VERSION` stays at 4: the downloaded repo set does not change.

### Derived Fields

| Field | Derivation rule |
|-------|-----------------|
| `AccessCheck.outcome` | `no_token` if the stored token is empty. Else `invalid_token` if `whoami` returned 401. Else `unreachable` if any call raised a connection error or timed out. Else `rate_limited` if any call returned 429. Else `error` if any call raised anything else. Else `all_granted` if every model is `granted`. Else `action_needed`. |
| `ModelAccess.status` | `granted` on 200. `pending` on `GatedRepoError` whose message contains "awaiting a review". `missing` on any other `GatedRepoError` or 403. `not_checked` when the token is invalid, or the model was not reached because the run stopped on `unreachable`, `rate_limited` or `error`. A model already `granted` in the same run keeps `granted`. |
| `TokenCheck.status` | `granted` on a successful `whoami`, `missing` on 401, `not_checked` otherwise. |
| Wrong-token-type tip shown first (EC-2) | `token.status == granted` and every model is `missing`. Shown with extra emphasis when `role == "fineGrained"` and `can_read_gated_repos` is not `true`. |
| Download allowed (BR-13) | `outcome == all_granted` for the current token. |

### State Transitions

`HuggingFaceSetupModel` (Kit):

| From | Event | To |
|------|-------|----|
| `steps(index)` | Next / Back | `steps(index ± 1)` |
| `steps(last)` | Token pasted, Continue | `checking` |
| any step or `checklist` | Skip for now | `skipped` (clears token, Whisper-only provisioning) |
| `checking` | Result `all_granted` | `downloading(progress)` |
| `checking` | Any other result | `checklist(result)` |
| `checklist(result)` | Check again | `checking` (button disabled while `checking`, EC-11) |
| `checking` | C-1 returns `409` | Stay in `checking`; poll `GET /api/provisioning` until `access_check_running` is false, then use `access_check` |
| `checklist(result)` | New token pasted | `checking` |
| `downloading` | Download completed | `completed` |
| `downloading` | Failed, `download_failure == "access"` | `checklist(access_check)` |
| `downloading` | Failed, other | `failed(message)` |
| Entry with a stored token (Settings, version bump, "Check HuggingFace access") | Open | `checking` (BR-19, BR-20) |
| Entry without a token | Open | `steps(0)` (wizard) or idle (Settings) |

## Contracts

### C-1: Access check

- **Type**: HTTP route
- **Surface**: `POST /api/provisioning/access-check` - checks the stored token and each gated model; downloads nothing. Plain `def` route, run in the threadpool (TD-3).
- **Stories**: provided by #158; used by #160, #161

| Input | Required | Values | Default | Notes |
|-------|----------|--------|---------|-------|
| (none) | - | - | - | Uses the stored token, so "Check again" never re-sends it (BR-12) |

**Output**: `200` with an `AccessCheck` (snake_case JSON). The result is also kept as the last result for the token.

```json
{
  "outcome": "action_needed",
  "token": {"status": "granted", "account": "jdoe", "role": "read", "can_read_gated_repos": null},
  "models": [
    {"repo_id": "pyannote/segmentation-3.0", "display_name": "Segmentation 3.0",
     "page_url": "https://huggingface.co/pyannote/segmentation-3.0", "status": "granted"},
    {"repo_id": "pyannote/speaker-diarization-community-1", "display_name": "Speaker diarization community-1",
     "page_url": "https://huggingface.co/pyannote/speaker-diarization-community-1", "status": "missing"}
  ],
  "detail": null,
  "checked_at": "2026-12-11T09:00:00Z"
}
```

| Case | Behavior |
|------|----------|
| EC-1 spaces in token | Already trimmed at `POST /api/provisioning/token`; checked as trimmed |
| No token stored | `200`, `outcome: no_token`, every line `not_checked` |
| BR-11 invalid token | `200`, `outcome: invalid_token`, token `missing`, models `not_checked` |
| EC-2 fine-grained without gated read | `200`, `outcome: action_needed`, token `granted` with `role: fineGrained`, models `missing` |
| EC-3 different account | `200`, `outcome: action_needed`, `token.account` set, affected models `missing` |
| EC-4 two of three accepted | `200`, two `granted`, one `missing` |
| EC-5 offline | `200`, `outcome: unreachable`, no line `missing` |
| EC-6 rate limited | `200`, `outcome: rate_limited`, no line `missing` |
| EC-8 manual approval | `200`, that model `pending` |
| EC-11 check already running (another C-1 call or the download pre-check) | `409` with `detail: "check_in_progress"` at once; the client polls C-2 |
| Unrecognized error (BR-14) | `200`, `outcome: error`, `detail` redacted, unchecked lines `not_checked` |

### C-2: Provisioning status additions

- **Type**: HTTP route (existing `GET /api/provisioning`, and every route returning `ProvisioningStatus`)
- **Surface**: `ProvisioningStatus` gains four fields - guide data, last check, check running, failure kind.
- **Stories**: provided by #158; used by #159, #161

| Input | Required | Values | Default | Notes |
|-------|----------|--------|---------|-------|
| `hf_setup.token_create_url` | Yes | `https://huggingface.co/settings/tokens/new?tokenType=read` | - | TD-7 |
| `hf_setup.gated_models` | Yes | list of `{repo_id, display_name, page_url}` | - | Gated subset of `DIARIZATION_MODELS`; present with or without a token (TD-2) |
| `access_check` | No | `AccessCheck` | `null` | Last result for the current token |
| `access_check_running` | Yes | bool | `false` | True while the lock is held |
| `download_failure` | No | `"access"`, `"other"` | `null` | Set when `download_state == failed`. On `access`, `download_error` is the plain-language summary from TD-4 |

**Output**: Existing fields unchanged. Swift decodes the new fields with `decodeIfPresent`, so an older stub or service still decodes. Between the #158 and #161 merges, Settings still shows `download_error` as text; the TD-4 summary keeps that readable.

| Case | Behavior |
|------|----------|
| BR-13 / EC-4 download with a missing grant | `POST /api/provisioning/models` starts the run; the run ends `failed`, `download_failure: access`, `access_check` set, nothing downloaded |
| EC-9 new gated model after an update | Version bump routes to the flow; entry with a stored token runs C-1; only the new model is `missing` |
| BR-20 all grants present | Check returns `all_granted`; download proceeds without any step shown |
| EC-10 revoked token at provisioning | Run ends `failed`, `download_failure: access`, `access_check.outcome: invalid_token` |
| EC-12 skip, then token in Settings | Settings stores the token, runs C-1, starts the download on `all_granted` |
| EC-10 revoked token, diarization of an uncached file fails | Meeting notice offers "Check HuggingFace access" (TD-8); Settings runs C-1; token line `missing` |

### C-3: Kit setup flow API

- **Type**: module API (`MeetingTranscriberKit`)
- **Surface**: `HuggingFaceSetupModel` (phases above; actions `next()`, `back()`, `submit(token:)`, `checkAgain()`, `skip()`, `refresh()`), `AccessChecklistPresentation(result:) -> lines, tips, summary`, `APIClient.checkAccess() async throws -> AccessCheck`.
- **Stories**: provided by #158; extended by #159 (steps), #160 (tips); used by #161

## Foundational Work

| Work | Needed by | Owner |
|------|-----------|-------|
| `DIARIZATION_MODELS` declaration, `huggingface_hub>=0.25.0`, C-1, C-2 (all fields), the download pre-check | #159, #160, #161, #132 | #158 |
| `HuggingFaceSetupModel`, `AccessChecklistPresentation`, the checklist view, `APIClient.checkAccess()`, stub service endpoint | #159, #160, #161 | #158 |
| Steps view and its host slot in `HuggingFaceSetupFlow` | #161, #132 | #159 |

## Test Strategy

- **Levels**:
  - Python unit (`tests/unit/test_provisioning.py`, new `tests/unit/test_hf_access.py`): outcome and line derivation for every row of the C-1 table, the lock, the reuse of an `all_granted` result, the download gate and its plain-language `download_error`, the download thread waiting on the lock, `required_repos()` derived from `DIARIZATION_MODELS`. A fake `_hf_client()` raises the real exception classes only where `huggingface_hub` is importable; otherwise it raises local stand-ins, like `_snapshot_downloader` tests do.
  - Python integration (`tests/integration/test_service.py`): C-1 and C-2 over the in-process httpx client, including token redaction in `detail`, and two concurrent C-1 requests that give one `200` and one `409`.
  - Swift Kit (`MeetingTranscriberKitTests`): decoding of C-1 and C-2 with and without the new fields, `HuggingFaceSetupModel` transitions (including EC-11 and the `409` poll), `AccessChecklistPresentation` lines and tip order.
  - Swift integration: `stub_service.py` serves C-1 with a scripted result.
  - README guard (#132): a unit test asserts `README.md` contains every gated model page URL and the token URL from `provisioning`.
  - Manual, per story PR: open the token link in a browser and confirm the Read type is selected (#159); build the app and confirm screenshots render and the steps work with the images removed (#159, EC-7).
- **Test data**: one shared fake HF client fixture in `tests/conftest.py`, scripted per repo (granted, gated, pending, 401, 429, connection error). Shared `AccessCheck` JSON fixtures for Swift tests in `ModelDecodingTests.swift`.
- **Verification**:
  - `pytest` - backend behavior and contracts.
  - `ruff check . && ruff format --check .` - lint gate.
  - `cd macos && swift run MeetingTranscriberKitTests` - Kit state machine, presentation, decoding.

## Story Dependencies and Order

| Order | Story | Depends on | Parallel with | Delivery |
|-------|-------|------------|---------------|----------|
| 1 | #158 | - | - | Own PR |
| 2 | #159 | #158 (C-2 guide data, C-3) | #160 | Own PR after #158 merges |
| 2 | #160 | #158 (C-1 facts, C-3) | #159 | Own PR after #158 merges |
| 3 | #161 | #158 (C-1, C-2), #159 (steps view for Settings) | #132 | Own PR after #159 merges |
| 3 | #132 | #159 (final step wording and token link) | #161 | Own PR after #159 merges |

## Shared-File Contention

| File or area | Stories | Coordination |
|--------------|---------|--------------|
| `backend/schemas.py` | #158 | #158 adds all C-1 and C-2 models; later stories read them only |
| `backend/services/provisioning.py` | #158 | #158 owns the declaration, check and gate; later stories change it only through a logged deviation |
| New `HuggingFaceSetupModel` (Kit) | #158, #159, #161 | #158 creates it; #159 adds the step phases; #161 adds the "entry with a stored token" path. `SetupPhase` and `ProvisioningController` stay unchanged (TD-6) |
| `macos/Sources/MeetingTranscriberKit/Models/Provisioning.swift` | #158 | #158 adds all C-1 and C-2 types |
| `macos/Sources/MeetingTranscriberKitTests/main.swift`, `ModelDecodingTests.swift` | #158, #159, #160, #161 | Append-only: each story registers its own suite and adds its own fixtures; #159 and #160 rebase on conflict |
| `tests/conftest.py` | #158, #161 | #158 adds the shared fake HF client fixture; later stories reuse it and add scripted cases only |
| `HuggingFaceSetupFlow` views | #158, #159, #160 | Separate files: checklist view (#158, then #160 adds tips), steps view (#159). #159 and #160 do not edit each other's file |
| `SetupWizardView.swift` | #158, #159 | #158 swaps the token form for the flow; #159 adds the intro and skip copy |
| `SettingsView.swift`, `SettingsTokenModel.swift` | #161 | #161 only; #158 leaves them compiling (TD-6) |
| `macos/scripts/stub_service.py` | #158, #161 | #158 adds C-1 and C-2; #161 adds a scripted `diarization_error` meeting if its integration test needs one |
| `README.md` | #132 | #132 only |
| `CHANGELOG.md` `[Unreleased]` | all | Each story adds its own line; rebase on conflict |

## Risks and Trade-offs

- **R-1**: OQ-5 is open. This plan assumes the service runs the check (TD-1). - If Engineering picks the native app, only C-1's provider moves; C-2, C-3 and the Kit flow stay. Confirm OQ-5 before #158 starts.
- **R-2**: `?tokenType=read` is undocumented and could stop working. - The step text also says to choose "Read"; a wrong type is caught by the checklist (EC-2 tip). #159 checks the link manually.
- **R-3**: `auth.accessToken.fineGrained.canReadGatedRepos` is undocumented. - Treat a missing field as unknown; the EC-2 tip rule does not depend on it.
- **R-4**: `whoami` has a strict, unpublished rate limit. - One `whoami` per check, single-flight lock, UI disables "Check again" while running, and the download reuses an `all_granted` result.
- **R-5**: `pending` is detected from message text. - All three models approve instantly today; an unknown message falls back to `missing`, which still offers the page button and "Check again".
- **R-6**: Settings stores a new token before it is checked (existing #104 behavior). A typo replaces a working token. - The checklist shows the problem at once, before the download starts.
- **R-7**: Raising `huggingface_hub` to 0.25 could conflict with whisperx or pyannote pins. - Dev already runs 0.36.2; #158 rebuilds the bundled service and runs a real provisioning once.
- **R-8**: Cached models hide a revoked token at diarization time, so diarization keeps working until the next provisioning. - Harmless for the user. EC-10 is met at the next provisioning (TD-4), or when a diarization of an uncached file fails (TD-8), or when the user opens Settings.

## Deviations

Append-only. Add one row for each changed or added decision. Do not edit or delete rows. A deviation that changes business behavior needs Product Manager approval first; after approval, update the spec in the same PR.

| Date | Story | Decision changed | Rationale |
|------|-------|------------------|-----------|
| 2026-12-11 | #159, #132 | BR-6: the token link pre-fills the Read type only; the step shows the name "Blah" to type, with a copy button (TD-7). Spec updated in this PR. | HuggingFace has no name pre-fill parameter. Approved by the maintainer (Product) during planning. |
