#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
paths=$(git config --file .gitmodules --get-regexp '^submodule\..*\.path$')
source_settings='\[source\..+\]|replace-with = "vendored-sources"|directory = "vendor"|(git|branch|rev|tag) = ".*"'
build_metadata='\[env\]|(VERGEN_GIT_COMMIT_DATE|VERGEN_GIT_SHA|GIT_HASH) = ".*"'
while read -r _ component; do
    [[ -e "$component/.git" ]] || continue

    # Limit cleanup to the standard ignored outputs from the Cargo recipes.
    git -C "$component" clean -fdX -- vendor/ vendor.tar
    for config in .cargo/config .cargo/config.toml; do
        file="$component/$config"
        [[ -f "$file" && ! -L "$file" ]] || continue
        git -C "$component" check-ignore -q -- "$config" || continue
        grep -Fxq '[source.vendored-sources]' "$file" || continue
        grep -Fxq 'directory = "vendor"' "$file" || continue
        # Preserve a local configuration carrying additional settings.
        if grep -Evq "^($source_settings|$build_metadata|[[:space:]]*)$" "$file"; then
            printf 'Review the local vendor configuration in %s\n' "$file" >&2
            continue
        fi
        rm -v -- "$file"
    done
done <<< "$paths"
