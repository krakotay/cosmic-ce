#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
source=$(cd "${1:-$root/../nectarlink}" && pwd)
assets="$root/packaging/phone-unlock"
out="$root/build"
package=cosmic-ce-phone-unlock
arch=$(dpkg --print-architecture)
multiarch=$(dpkg-architecture -qDEB_HOST_MULTIARCH)
revision=$(git -C "$source" rev-parse --short HEAD)
version="0.1+git$(git -C "$source" show -s --format=%cd --date=format:%Y%m%d HEAD).$revision"

mkdir -p "$out"
stage=$(mktemp -d "$out/.phone-unlock-deb.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT

unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
export NO_PROXY='*' no_proxy='*'
export CARGO_TARGET_DIR="$out/phone-unlock/target"
(
    cd "$source"
    cargo build --locked --release -p nectarlink-pam-unlock --lib \
        --message-format=json-render-diagnostics > "$stage/cargo-artifacts.json"
    python3 - "$stage/cargo-artifacts.json" > "$stage/rust-library-dirs" <<'PY'
import json
from pathlib import Path
import sys

with open(sys.argv[1]) as messages:
    paths = {
        str(Path(filename).parent)
        for line in messages
        if (message := json.loads(line)).get("reason") == "compiler-artifact"
        for filename in message["filenames"]
        if filename.endswith((".rlib", ".rmeta", ".so"))
    }
for path in sorted(paths):
    print(path)
PY
    library_args=()
    while IFS= read -r directory; do
        library_args+=(-L "dependency=$directory")
    done < "$stage/rust-library-dirs"
    rustc --edition 2024 -C opt-level=2 -C strip=debuginfo \
        "${library_args[@]}" \
        --extern "pam_nectarlink_phone_unlock=$CARGO_TARGET_DIR/release/libpam_nectarlink_phone_unlock.rlib" \
        "$assets/enrollment.rs" -o "$stage/enrollment"
)
rm "$stage/cargo-artifacts.json" "$stage/rust-library-dirs"

mkdir -p "$stage/DEBIAN"
install -Dm0644 "$assets/nectarlink-phone-lock" "$stage/etc/pam.d/nectarlink-phone-lock"
install -d -m0755 "$stage/etc/nectarlink/phone-unlock"
install -Dm0644 "$CARGO_TARGET_DIR/release/libpam_nectarlink_phone_unlock.so" \
    "$stage/usr/lib/$multiarch/security/libpam_nectarlink_phone_unlock.so"
install -Dm0755 "$stage/enrollment" "$stage/usr/libexec/cosmic-phone-unlock-enrollment"
rm "$stage/enrollment"
install -Dm0755 "$assets/setup.py" "$stage/usr/bin/cosmic-phone-unlock"
install -Dm0644 "$assets/cosmic-phone-unlock.desktop" "$stage/usr/share/applications/cosmic-phone-unlock.desktop"
install -Dm0644 "$assets/copyright" "$stage/usr/share/doc/$package/copyright"

libc_version=$(readelf --version-info \
    "$stage/usr/libexec/cosmic-phone-unlock-enrollment" \
    "$stage/usr/lib/$multiarch/security/libpam_nectarlink_phone_unlock.so" |
    sed -nE 's/.*Name: GLIBC_([0-9.]+).*/\1/p' | sort -V | tail -n 1)
test -n "$libc_version"

cat > "$stage/DEBIAN/control" <<EOF
Package: $package
Version: $version
Architecture: $arch
Maintainer: COSMIC CE <cosmic-ce@users.noreply.github.com>
Section: admin
Priority: optional
Depends: libc6 (>= $libc_version), libgcc-s1, libpam0g, libpam-runtime, libpam-modules, pkexec, python3, zenity
Description: Optional NectarLink phone unlock for the COSMIC lock screen
 Registers a paired Android phone for a local account and installs the
 dedicated PAM service. A cosmic-greeter with phone unlock support is
 needed to use the lock screen action.
EOF
printf '%s\n' /etc/pam.d/nectarlink-phone-lock > "$stage/DEBIAN/conffiles"
dpkg-deb --build --root-owner-group "$stage" "$out/${package}_${version}_${arch}.deb"
