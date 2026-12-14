# Guided setup screenshots

Annotated screenshots for the guided HuggingFace setup in the macOS wizard (#159, spec `docs/specs/guided-huggingface-setup.md` BR-7). The maintainer captures and updates them by hand (OQ-3).

`scripts/build_app.sh` copies every `*.png` here into `Blah.app/Contents/Resources/HFSetup/`. A missing file hides that step's image. The step still works from its text and buttons (EC-7).

## Files

| File | Step | Page | Mark |
|------|------|------|------|
| `hf-account.png` | 1. Create or sign in to an account | https://huggingface.co/join | The email field and the Next button. Optionally the "Log in" link for existing users. |
| `hf-conditions.png` | 2. Accept each model's conditions | https://huggingface.co/pyannote/speaker-diarization-3.1 (signed in, conditions not yet accepted) | The access form at the top of the page: the company or university field, the website or use case field, and the Agree button. |
| `hf-token.png` | 3. Create a token | https://huggingface.co/settings/tokens/new?tokenType=read | The selected "Read" tab, the token name field (type `Blah`), and the "Create token" button. |
| `hf-paste.png` | 4. Paste your token | The dialog HuggingFace shows right after "Create token" | The Copy button next to the new token. |

## How to capture

1. Use a test HuggingFace account, or blur your username, email, avatar and any token value before saving. Never ship a real token.
2. For the conditions shot, use a model whose conditions that account has not accepted yet, so the form shows.
3. Use a Retina display with the browser at 100% zoom. Capture with Cmd+Shift+4 and drag a region, so the file is 2x.
4. Crop to the area the step is about, not the whole window. Leave out the address bar, tabs, the site header and side panels:
   - `hf-account.png`: the sign-up card, from "Join Hugging Face" to "Already have an account? Log in".
   - `hf-conditions.png`: the access box, from "You need to agree…" to the Agree button, plus your callout.
   - `hf-token.png`: from "Create new Access Token" to the Create token button, plus your callouts.
   - `hf-paste.png`: the "Save your Access Token" dialog, plus your callout.
5. Keep each region between 400 and 760 points wide (800 to 1520 px). The wizard column is 520 points: wider regions shrink their text, and the app never enlarges a narrow one.
6. Mark each control with a red rounded rectangle (2-3 px stroke). Add a short callout or a numbered badge when a shot marks more than one control.
7. Export as PNG. Do not resize the file after capture. Keep each file under 400 KB.
8. Use light mode. The image sits on both light and dark wizard backgrounds, so keep the page's own background.

## Check

Run `scripts/build_app.sh`, open `build/Blah.app`, and walk the four steps. Each image should be readable at the wizard's width. Then remove one PNG, rebuild, and confirm that step still reads well without it.
