#!/usr/bin/env bash
# Fail when the service code changed after the commit the pinned service was
# built from (#167). The macOS app embeds a prebuilt service pinned in
# macos/service-manifest.json; if backend code moves on without a rebuild, the
# app ships calling endpoints the bundled service does not have.
#
# Fix a failure by rebuilding and re-pinning the service (docs/packaging.md,
# macos/scripts/package_service.sh).
#
# Needs full git history (actions/checkout with fetch-depth: 0).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MANIFEST="${MANIFEST:-${ROOT}/macos/service-manifest.json}"

# Everything frozen into the service that changes its behavior. CHANGELOG.md is
# bundled too, but only feeds "What's new" text, so it does not gate.
SERVICE_PATHS=(
  backend
  config.py
  service_main.py
  templates
  requirements.txt
  MeetingTranscriber.spec
)

PINNED=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['source_commit'])" "${MANIFEST}")

if ! git -C "${ROOT}" cat-file -e "${PINNED}^{commit}" 2>/dev/null; then
  echo "::error::Pinned service commit ${PINNED} is not in this checkout (needs fetch-depth: 0)."
  exit 1
fi

CHANGED=$(git -C "${ROOT}" diff --name-only "${PINNED}" HEAD -- "${SERVICE_PATHS[@]}")
if [ -n "${CHANGED}" ]; then
  echo "::error::The bundled service is stale: these files changed after the pinned commit ${PINNED}."
  echo "${CHANGED}" | sed 's/^/  /'
  echo "Rebuild and re-pin the service: see docs/packaging.md."
  exit 1
fi

echo "Bundled service is current with ${PINNED}."
