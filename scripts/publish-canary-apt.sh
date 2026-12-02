#!/usr/bin/env bash
set -euo pipefail

packages=$(realpath "${1:?package artifact directory}")
site=$(realpath -m "${2:?APT archive output directory}")
channel=${3:-canary}
keyring=$(realpath packaging/cosmic-ce-archive.asc)
run_id=${GITHUB_RUN_ID:?}
canary_archive=${CANARY_APT_ARCHIVE:-https://krakotay.github.io/cosmic-ce/apt}
stable_archive=${STABLE_APT_ARCHIVE:-https://krakotay.github.io/cosmic-ce/apt-stable}
canary_name=apt
stable_name=apt-stable
case "$channel" in
    canary) archive=$canary_archive; archive_name=$canary_name
            other_archive=$stable_archive; other_name=$stable_name; other_channel=stable ;;
    stable) archive=$stable_archive; archive_name=$stable_name
            other_archive=$canary_archive; other_name=$canary_name; other_channel=canary
            stable_version=${STABLE_TAG:?missing stable release tag}
            [[ "$stable_version" =~ ^v[0-9]+[.][0-9]+[.][0-9]+$ ]]
            stable_version=${stable_version#v} ;;
    *) exit 2 ;;
esac
[[ "$run_id" =~ ^[0-9]+$ ]]
package_build="$run_id[.][1-9][0-9]*"
shopt -s nullglob
artifacts=("$packages"/deb-*/*.deb)
if (( !${#artifacts[@]} )); then
    echo 'No DEBs to add to the APT archive.'
    [[ "$channel" == canary ]] && exit 0
    exit 1
fi

export GNUPGHOME
GNUPGHOME=$(mktemp -d)
trap 'gpgconf --kill gpg-agent; rm -rf "$GNUPGHOME"' EXIT

gpg --batch --import "$keyring"
printf '%s\n' "${APT_SIGNING_KEY:?missing APT signing key}" | gpg --batch --import
unset APT_SIGNING_KEY
fingerprint=$(gpg --batch --show-keys --with-colons "$keyring" | awk -F: '$1 == "fpr" && !seen++ {print $10}')
gpg --batch --dearmor --output "$GNUPGHOME/cosmic-ce.gpg" "$keyring"

apt_site="$site/$archive_name"
index=dists/noble/main/binary-amd64
mkdir -p "$apt_site/pool" "$apt_site/$index"
install -m 0644 "$keyring" "$apt_site/cosmic-ce-archive.asc"

declare -A package_paths package_versions stable_hashes
stable_build='[0-9]+[.][1-9][0-9]*'
if [[ "$channel" == stable ]]; then
    gpgv --keyring "$GNUPGHOME/cosmic-ce.gpg" --output "$GNUPGHOME/stable.tsv" \
        "$packages/deb-stable/packages.tsv.asc"
    {
        read -r header
        [[ "$header" == 'COSMIC CE stable packages v1' ]]
        while IFS=$'\t' read -r platform name architecture file hash; do
            [[ "$platform" == pop24.04 ]] || continue
            [[ "$architecture" =~ ^(amd64|all)$ && "$name" =~ ^[a-z0-9][a-z0-9+.-]+$ &&
                "$file" == "${name//+/.}_pop24.04_${architecture}_$stable_version.deb" &&
                "$hash" =~ ^[0-9a-f]{64}$ && ! -v "stable_hashes[$file]" ]]
            stable_hashes[$file]=$hash
        done
    } < "$GNUPGHOME/stable.tsv"
    [[ "${#stable_hashes[@]}" == "${#artifacts[@]}" ]]
    package_build=$stable_build
fi

for artifact in "${artifacts[@]}"; do
    name=$(dpkg-deb --field "$artifact" Package)
    version=$(dpkg-deb --field "$artifact" Version)
    architecture=$(dpkg-deb --field "$artifact" Architecture)
    [[ "$name" =~ ^[a-z0-9][a-z0-9+.-]+$ && "$version" =~ [+]cosmicce0[.]build$package_build$ &&
        "$architecture" =~ ^(amd64|all)$ && "${artifact##*/}" =~ ^[a-zA-Z0-9+._~:-]+[.]deb$ ]]
    if [[ "$channel" == stable ]]; then
        file=${artifact##*/}
        [[ "${version#*:}" == "$stable_version+cosmicce0.build"* && -v "stable_hashes[$file]" &&
            "$file" == "${name//+/.}_pop24.04_${architecture}_$stable_version.deb" ]]
        printf '%s  %s\n' "${stable_hashes[$file]}" "$artifact" | sha256sum --check --status
    fi
    if [[ -v "package_paths[$name]" ]]; then
        printf 'Multiple artifacts provide %s\n' "$name" >&2
        exit 1
    fi
    package_paths[$name]=$artifact
    package_versions[$name]=$version
done

curl_args=(--noproxy '*' --silent --show-error --location --retry 3)
fresh="?publication=$run_id.${GITHUB_RUN_ATTEMPT:-1}.$(date +%s%N)"

check_download() {
    local url=$1 path=$2 hash=$3
    curl "${curl_args[@]}" --fail "$url$fresh" --output "$path" &&
        printf '%s  %s\n' "$hash" "$path" | sha256sum --check --status
}

index_hash() {
    awk -v file="$2" '
            /^SHA256:$/ {sha256=1; next}
            /^[^ ]/ {sha256=0}
            sha256 && $3 == file {print $1}
    ' "$1"
}

# Verify the signed package index before either carrying packages forward or
# preserving the other channel in the next GitHub Pages deployment.
read_archive() {
    local url=$1 origin=$2 path=$3 status expected
    mkdir -p "$path/$index" || return 1
    status=$(curl "${curl_args[@]}" --write-out '%{http_code}' --output "$path/dists/noble/InRelease" \
        "$url/dists/noble/InRelease$fresh") || return 1
    case "$status" in
        200) ;;
        404) return 4 ;;
        *) printf 'Could not read %s (HTTP %s).\n' "$url" "$status" >&2; return 1 ;;
    esac
    gpgv --keyring "$GNUPGHOME/cosmic-ce.gpg" --output "$path/dists/noble/Release" \
        "$path/dists/noble/InRelease" || return 1
    grep -Fxq "Origin: cosmic-ce-$origin" "$path/dists/noble/Release" || return 1
    expected=$(index_hash "$path/dists/noble/Release" main/binary-amd64/Packages) || return 1
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
    check_download "$url/$index/Packages" "$path/$index/Packages" "$expected" || return 1
    awk -v RS='' -F '\n' '
            {
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^Package: /) name = substr($i, 10)
                    if ($i ~ /^Version: /) version = substr($i, 10)
                    if ($i ~ /^Filename: /) file = substr($i, 11)
                    if ($i ~ /^SHA256: /) hash = substr($i, 9)
                }
                if (!(name && version && file && hash)) exit 1
                print name, version, file, hash
                name = version = file = hash = ""
            }
    ' "$path/$index/Packages" > "$path/packages.list"
}

valid_row() {
    [[ "$1" =~ ^[a-z0-9][a-z0-9+.-]+$ && "$2" =~ ^pool/[a-zA-Z0-9+._~:-]+[.]deb$ &&
        "$3" =~ ^[0-9a-f]{64}$ ]]
}

previous="$GNUPGHOME/previous"
if read_archive "$archive" "$channel" "$previous"; then
    if [[ "$channel" == canary ]]; then
        while read -r name version file hash; do
            valid_row "$name" "$file" "$hash"
            if [[ -v "package_versions[$name]" ]] &&
                dpkg --compare-versions "${package_versions[$name]}" ge "$version"; then
                continue
            fi
            saved="$GNUPGHOME/${file##*/}"
            check_download "$archive/$file" "$saved" "$hash"
            package_paths[$name]=$saved
            package_versions[$name]=$version
        done < "$previous/packages.list"
    else
        previous_version=$(awk '$1 == "cosmic-session" {print $2}' "$previous/packages.list")
        [[ "$previous_version" =~ [+]cosmicce0[.]build$stable_build$ && -v 'package_versions[cosmic-session]' ]]
        dpkg --compare-versions "${package_versions[cosmic-session]}" ge "$previous_version"
    fi
else
    [[ $? == 4 ]]
fi

other="$GNUPGHOME/other"
if read_archive "$other_archive" "$other_channel" "$other"; then
    other_site="$site/$other_name"
    mkdir -p "$other_site/pool"
    while read -r name version file hash; do
        valid_row "$name" "$file" "$hash"
        check_download "$other_archive/$file" "$other_site/$file" "$hash"
    done < "$other/packages.list"
    cut -d' ' -f1 "$other/packages.list" | LC_ALL=C sort -u > "$other_site/packages.txt"
    expected=$(index_hash "$other/dists/noble/Release" main/binary-amd64/Packages.gz)
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]]
    check_download "$other_archive/$index/Packages.gz" "$other/$index/Packages.gz" "$expected"
    curl "${curl_args[@]}" --fail "$other_archive/dists/noble/Release.gpg$fresh" \
        --output "$other/dists/noble/Release.gpg"
    gpgv --keyring "$GNUPGHOME/cosmic-ce.gpg" "$other/dists/noble/Release.gpg" "$other/dists/noble/Release"
    mv "$other/dists" "$other_site/"
    for metadata in source-commit.txt source-components.txt; do
        curl "${curl_args[@]}" --fail "$other_archive/$metadata$fresh" --output "$other_site/$metadata"
    done
    install -m 0644 "$keyring" "$other_site/cosmic-ce-archive.asc"
else
    [[ $? == 4 ]]
fi

for artifact in "${package_paths[@]}"; do
    install -m 0644 "$artifact" "$apt_site/pool/${artifact##*/}"
done
printf '%s\n' "${!package_paths[@]}" | LC_ALL=C sort > "$apt_site/packages.txt"

source_commit=$(git rev-parse "${STABLE_TAG:-HEAD}^{commit}")
printf '%s\n' "$source_commit" > "$apt_site/source-commit.txt"
git ls-tree "$source_commit" | awk '$1 == "160000" {print $3, $4}' > "$apt_site/source-components.txt"

{
    printf '#!/usr/bin/env bash\n'
    cat scripts/cosmic-ce-install.sh scripts/cosmic-ce-apt.sh
    printf '\nmain --%s --add-apt-repository "$@"\n' "$channel"
} > "$apt_site/install.sh"
bash -n "$apt_site/install.sh"
if [[ -d "$site/$other_name" ]]; then
    sed "s/^main --$channel /main --$other_channel /" "$apt_site/install.sh" > "$site/$other_name/install.sh"
fi
{
    printf '#!/usr/bin/env bash\n'
    cat scripts/cosmic-ce-install.sh scripts/cosmic-ce-apt.sh
    printf '\nmain rollback "$@"\n'
} > "$site/rollback.sh"
bash -n "$site/rollback.sh"

cat > "$site/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>COSMIC CE APT archives</title>
<h1>COSMIC CE APT archives</h1>
<p>Signed Stable and Canary updates for Pop!_OS 24.04 (amd64).</p>
<ul>
  <li><a href="https://github.com/krakotay/cosmic-ce#automatic-updates-on-popos">Configure automatic updates</a></li>
  <li><a href="apt-stable/packages.txt">List Stable packages</a></li>
  <li><a href="apt/packages.txt">List Canary packages</a></li>
</ul>
</html>
HTML

cd "$apt_site"
apt-ftparchive packages pool > "$index/Packages"
gzip -n -9 -c "$index/Packages" > "$index/Packages.gz"
apt-ftparchive \
    -o "APT::FTPArchive::Release::Origin=cosmic-ce-$channel" \
    -o "APT::FTPArchive::Release::Label=COSMIC CE ${channel^}" \
    -o "APT::FTPArchive::Release::Suite=$channel" \
    -o APT::FTPArchive::Release::Codename=noble \
    -o APT::FTPArchive::Release::Architectures=amd64 \
    -o APT::FTPArchive::Release::Components=main \
    release dists/noble > dists/noble/Release

gpg --batch --local-user "$fingerprint" --clearsign --output dists/noble/InRelease dists/noble/Release
gpg --batch --local-user "$fingerprint" --armor --detach-sign --output dists/noble/Release.gpg dists/noble/Release
gpgv --keyring "$GNUPGHOME/cosmic-ce.gpg" dists/noble/InRelease
