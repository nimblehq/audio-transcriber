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
3. Capture only the relevant part of the browser window, not the whole screen. Leave out the address bar and tabs.
4. Mark each control with a red rounded rectangle (2-3 px stroke). Add a small numbered badge when a shot marks more than one control, in the order the user clicks.
5. Export as PNG, about 1040 px wide (2x of the 520 pt wizard column). Keep each file under 300 KB.
6. Use light mode. The image sits on both light and dark wizard backgrounds, so keep the page's own background.

## Check

Run `scripts/build_app.sh`, open `build/Blah.app`, and walk the four steps. Each image should be readable at the wizard's width. Then remove one PNG, rebuild, and confirm that step still reads well without it.
