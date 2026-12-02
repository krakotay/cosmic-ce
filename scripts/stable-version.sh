#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
read -r upstream < "$root/packaging/stable-upstream-version"
if [[ ! "$upstream" =~ ^(0|[1-9][0-9]*)[.](0|[1-9][0-9]*)[.](0|[1-9][0-9]*)$ ]]; then
    printf 'Invalid stable upstream version: %s\n' "$upstream" >&2
    exit 1
fi

printf '%s.%s\n' "${upstream%.*}" "$((${upstream##*.} + 1))"
