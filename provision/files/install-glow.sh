#!/usr/bin/env bash
set -euo pipefail
umask 022
manifest="${1:-/opt/tws-provision/glow-release.json}"
version=$(jq -er '.version' "$manifest")
url=$(jq -er '.url' "$manifest")
checksum=$(jq -er '.sha256' "$manifest")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$url" == "https://github.com/charmbracelet/glow/releases/download/v$version/glow_${version}_Linux_x86_64.tar.gz" ]]
[[ "$checksum" =~ ^[a-f0-9]{64}$ ]]
if [ -x /usr/local/bin/glow ] && [[ "$(/usr/local/bin/glow --version)" == *"$version"* ]]; then exit 0; fi
temporary=$(mktemp -d)
trap 'rm -rf -- "$temporary"' EXIT
curl --fail --location --retry 3 --connect-timeout 15 --max-time 180 "$url" -o "$temporary/glow.tar.gz"
printf '%s  %s\n' "$checksum" "$temporary/glow.tar.gz" | sha256sum --check --status
tar -xzf "$temporary/glow.tar.gz" -C "$temporary" --strip-components=1
install -o root -g root -m 0755 "$temporary/glow" /usr/local/bin/glow
install -D -o root -g root -m 0644 "$temporary/completions/glow.bash" /usr/local/share/bash-completion/completions/glow
install -D -o root -g root -m 0644 "$temporary/manpages/glow.1.gz" /usr/local/share/man/man1/glow.1.gz
/usr/local/bin/glow --version
