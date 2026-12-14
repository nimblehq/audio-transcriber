# Spec: Guided HuggingFace Setup

## Overview

### Problem Statement

Installing Blah is now a download and a double-click, but speaker diarization still depends on three steps that happen outside the app, on HuggingFace: creating an account, accepting the access conditions on three gated pyannote models, and creating an access token. The setup wizard only asks for a token. It does not explain where the token comes from, which models need their conditions accepted, or which token type works. A user who misses a step finds out only after a multi-minute model download fails with a raw "gated repo" error, or, before #150, through meetings where every speaker is "Unknown". Today, non-technical users on the sales team cannot finish this setup without the maintainer's help, which blocks rolling the app out to more of Nimble.

### Goals

- A non-technical user can enable speaker diarization on their own, with no help from the maintainer.
- The app tells the user exactly which step is missing, before any large download starts.
- Users whose access breaks later (a new gated model, a revoked token) are guided back with the same flow, not a raw error.
- The written docs (README) give the same steps in the same order as the app.

### Scope

This spec covers:
- A guided HuggingFace setup in the macOS first-run wizard: account, model conditions, token.
- A live checklist that verifies the token and access to each gated model.
- The same guidance and checklist in macOS Settings, when adding or fixing the token later.
- Recovery for existing users whose access to a required gated model is missing.
- Inline troubleshooting for known failure causes.
- Aligning the README setup steps with the in-app flow.

Out of scope:
- The web SPA (run from source). Developers using it follow the README.
- Sign in with HuggingFace (OAuth) instead of pasting a token. See OQ-1.
- Bundling or mirroring the pyannote weights to remove the HuggingFace step entirely. Rejected; see OQ-2.
- Model download mechanics, progress reporting and token storage. These are owned by [local-transcription-service.md](local-transcription-service.md) (BR-8 to BR-11) and issue #97.
- The rest of first-run setup. This spec replaces the token-entry part of [native-macos-app.md](native-macos-app.md) BR-12 and BR-13, and that spec stays the owner of the overall wizard.

## User Stories

### End User (first-time setup)

- As an **End User**, I can follow a guided setup in the wizard that explains what diarization gives me, then walks me through numbered steps (account, accept each model's conditions, create a pre-filled token), each with a button to the right HuggingFace page and a screenshot of what to click, so that I can finish without searching or guessing.
- As an **End User**, I can paste my token and see a checklist confirming the token and my access to each model, fix any missing step, and select "Check again" without restarting, so that I know exactly what is left and finish in one sitting.
- As an **End User**, I can skip diarization for now and see clearly what I lose and where to set it up later, so that I can still start transcribing.

### End User (later, from Settings or after an update)

- As an **End User**, I can open the same guided steps and checklist from Settings, so that I can add a token I skipped or fix one that stopped working.
- As an **End User** whose setup worked before, I can see which single model needs my action when the app starts requiring a new one, so that I don't redo the whole setup.

### Maintainer

- As the **Maintainer**, I can point new users to the app (or the README) instead of walking them through setup myself, so that onboarding no longer depends on me.

## Business Rules

### Guided Steps

| # | Rule | Rationale |
|---|------|-----------|
| BR-1 | The guided flow presents the HuggingFace steps in this order: create or sign in to an account, accept the conditions on each gated model, create a token, paste the token. | Accepting conditions requires being signed in, and pasting the token last lets one check verify everything. |
| BR-2 | The flow lists every gated model the app requires, each with its own button that opens that model's HuggingFace page. | The most common failure is missing one of several models; one link per model removes the search. |
| BR-3 | The list of gated models shown in the flow comes from the same source as the list of models the app downloads. | A model added to the download list (as community-1 was in #150) must appear in the guidance automatically, or the guidance goes stale. |
| BR-4 | Each model step tells the user what the HuggingFace form asks for (company or university, website or use case) and that approval is instant. | Users hesitate at an unexpected form, or wait for a manual approval that never comes. |
| BR-5 | The flow states that accepting a model's conditions shares the user's HuggingFace username and email with the model's authors. | Users should consent knowingly; the app is built on a privacy promise. |
| BR-6 | The token step opens HuggingFace's token-creation page pre-filled with the classic Read token type, and shows a name that identifies Blah for the user to copy into the name field. | HuggingFace defaults to a fine-grained token with no gated access, which is the main silent failure. A Read token works for all three models (OQ-4). HuggingFace offers no parameter to pre-fill the name. |
| BR-7 | Each step shows an annotated screenshot of the HuggingFace page the user will land on, marking the control to use. | Non-technical users need to recognize the page and the button. |

### Verification Checklist

| # | Rule | Rationale |
|---|------|-----------|
| BR-8 | After a token is pasted, the app checks that the token is valid and that it grants access to each required gated model, without downloading any model weights. | Problems must surface in seconds, not after a multi-minute download. |
| BR-9 | The checklist shows one line for the token and one line per gated model, each marked as granted, missing, or not checked. | The user needs to see exactly which step is left. |
| BR-10 | A missing model line names the fix ("Open this model's page and click Agree") and offers a button to that page. | The raw gated-repo error does not tell a non-technical user what to do. |
| BR-11 | An invalid token is reported as a token problem, separate from model access problems, and the model lines are shown as not checked. | Model checks are meaningless with a bad token, and mixing the two confuses the fix. |
| BR-12 | The user can re-run the checks with "Check again" at any time, without re-entering the token. | Users fix steps in the browser and come back; restarting setup loses progress. |
| BR-13 | The model download that enables diarization starts only after every checklist line is granted. | Starting a download that will fail wastes time and ends in the error this feature removes. |
| BR-14 | Raw HuggingFace error text is never the only message shown; any unrecognized error is shown under a plain-language summary, with secrets redacted. | Keeps the screen readable and consistent with #139 and #157. |

### Optional Diarization

| # | Rule | Rationale |
|---|------|-----------|
| BR-15 | The guided path is the default choice in the wizard; "Skip for now" stays available on every step. | Diarization is the main value, but transcription must never be blocked by a third-party account. |
| BR-16 | Skipping states what is lost (all speakers shown as one) and where to set it up later (Settings). | Users who skip must know how to come back. |
| BR-17 | Skipping diarization never blocks finishing setup or transcribing. | Preserves the graceful degradation in local-transcription-service BR-10. |

### Existing Users and Settings

| # | Rule | Rationale |
|---|------|-----------|
| BR-18 | Settings offers the same steps and checklist as the wizard. | One flow to learn, document and maintain. |
| BR-19 | When provisioning fails because a required gated model is not accepted, the app shows the checklist with only the missing models flagged, instead of the raw error. | Existing users with a working token should only see the one step they need. |
| BR-20 | A user who already has every grant sees the checklist pass and is not asked to repeat steps. | Avoids redundant work after updates. |

### Troubleshooting

| # | Rule | Rationale |
|---|------|-----------|
| BR-21 | The flow offers inline tips for known causes: wrong token type, token from a different account than the one that accepted the conditions, incomplete paste, expired or deleted token. | These cover the failures seen so far; the user has no other help channel. |
| BR-22 | The app offers no contact or support channel in this flow. | Decision: tips only. The goal is self-service. |

### Documentation

| # | Rule | Rationale |
|---|------|-----------|
| BR-23 | The README lists the same steps, in the same order, with the same model links and token settings as the app. | Users and the maintainer should never get conflicting instructions. |

## Edge Cases

| # | Scenario | Expected Behavior |
|---|----------|--------------------|
| EC-1 | User pastes a token with leading or trailing spaces. | The app trims it before checking. |
| EC-2 | User pastes a fine-grained token without gated-repo read permission. | The token line passes, every model line shows missing, and the tip for wrong token type is shown first. |
| EC-3 | User accepted the conditions on one HuggingFace account and created the token on another. | Model lines show missing; the "different account" tip is shown, naming the account the token belongs to. |
| EC-4 | User accepted two of three models. | Two lines show granted, one shows missing with its page button; the download does not start (BR-13). |
| EC-5 | No internet connection during checks. | The checklist reports it cannot reach HuggingFace, keeps the token, and offers "Check again"; no line is marked missing. |
| EC-6 | HuggingFace rate-limits the checks. | The app shows a "try again in a few minutes" message and does not mark lines as missing. |
| EC-7 | HuggingFace changes its page layout, so a screenshot no longer matches. | Steps stay usable from text and buttons alone; screenshots are an aid, not the only instruction. |
| EC-8 | A model's gate switches from instant to manual approval. | A missing line explains that approval may take time and offers "Check again"; the user can skip and finish later. |
| EC-9 | An app update adds a new gated model to the required list. | Existing users see the checklist with only that model flagged (BR-19); new users see it in the steps (BR-3). |
| EC-10 | User revokes the token or it expires after a year unused. | The next provisioning or diarization failure shows the checklist with the token line flagged and the "expired or deleted token" tip. |
| EC-11 | User selects "Check again" while a check is already running. | The second request is ignored until the first finishes. |
| EC-12 | User skips, then later adds a token in Settings. | Settings runs the same checklist; once all lines pass, the diarization download starts. |

## Open Questions

| # | Question | Owner | Status |
|---|----------|-------|--------|
| OQ-1 | Should a later phase replace token pasting with "Sign in with HuggingFace" (OAuth with PKCE, loopback redirect, `gated-repos` scope)? Users would still accept model conditions in the browser. | Product / Engineering | Open — deferred. Removes the token step but not the conditions step. |
| OQ-2 | Should Blah bundle or mirror the pyannote weights (MIT for segmentation-3.0 and 3.1, CC-BY-4.0 for community-1) and remove the HuggingFace step entirely? | Product | Resolved — no. Users go through HuggingFace and accept pyannote's conditions. |
| OQ-3 | How are the annotated screenshots kept current when HuggingFace changes its UI? | Design / Engineering | Resolved — the maintainer updates them manually. |
| OQ-4 | Does a classic Read token reliably download all three gated models, or is a fine-grained token with gated-repo read safer as the pre-filled default? | Engineering | Resolved — a classic Read token works; it is the pre-filled default (BR-6). |
| OQ-5 | Where do the pre-filled token link and per-model access checks run: the bundled service or the native app? | Engineering | Resolved — the bundled service runs the checks with huggingface_hub 0.25 or later (`auth_check`); the app shows the results. |
| OQ-6 | Should the README's source-install path also get a check command (for example `make check-hf`)? | Engineering | Open |
| OQ-7 | Which surfaces are in scope? | Product | Resolved — macOS wizard, macOS Settings, README. Web SPA excluded. |
| OQ-8 | Should diarization be required? | Product | Resolved — optional, but the guided path is the default. |
| OQ-9 | Should the app offer a support channel or a copyable help report? | Product | Resolved — no; troubleshooting tips only. |
| OQ-10 | Does this extend native-macos-app.md or stand alone? | Product | Resolved — separate spec; native-macos-app.md BR-12 and BR-13 should link here. |
