#!/bin/bash
set -euo pipefail

nvim_bin="${NVIM_BIN:-nvim}"

if ! command -v "$nvim_bin" >/dev/null 2>&1; then
  echo "❌ Neovim is required to check that GitHub is only reached through octo.gh. Install it or set NVIM_BIN."
  exit 1
fi

exec "$nvim_bin" --clean --headless -l "$(dirname "$0")/lint_gh_gateway.lua" "$@"
