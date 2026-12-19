#!/bin/bash
# Meitou (Kenshi) dedicated server: installs or updates the release's Linux build, the RCON client
# (gorcon/rcon-cli) and the console wrapper start.sh. Runs in the installer container on /mnt/server.
# Saves, settings and caches live in data/ and are never touched.
set -euo pipefail
REPO="VlcekM/MeitouClient"
RCON_VERSION="0.10.3"
JQ_VERSION="1.8.1"

if ! command -v jq >/dev/null || ! command -v unzip >/dev/null || ! command -v curl >/dev/null; then
    apt-get update -qq && apt-get install -y -qq --no-install-recommends curl jq unzip ca-certificates >/dev/null
fi

cd /mnt/server
api() { curl -fsSL -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO/$1"; }

# The repository's "latest" release is the launcher's, so pick the newest non-prerelease that ships the server zip.
if [ -z "${VERSION:-}" ] || [ "${VERSION}" = "latest" ]; then
    TAG=$(api "releases?per_page=30" | jq -r '[.[] | select(.prerelease | not)
        | select(any(.assets[]; .name | test("^Meitou-.*-linux-x64\\.zip$")))][0].tag_name')
else
    TAG="v${VERSION#v}"
fi
URL=$(api "releases/tags/$TAG" | jq -r '.assets[] | select(.name | test("^Meitou-.*-linux-x64\\.zip$")) | .browser_download_url' | head -n1)
if [ -z "$TAG" ] || [ "$TAG" = "null" ] || [ -z "$URL" ]; then
    echo "No Linux server build found for version '${VERSION:-latest}'"
    exit 1
fi
echo "Installing Meitou $TAG"

# Downloads go to the server volume: the installer's /tmp is a small tmpfs (Wings tmpfs_size, 100 MB by
# default) and the release zip is larger than that.
DL=/mnt/server/.install
rm -rf "$DL" && mkdir -p "$DL"
curl -fL --retry 3 -o "$DL/meitou.zip" "$URL"
rm -rf meitou.new && mkdir meitou.new
unzip -q "$DL/meitou.zip" -d meitou.new
top=$(find meitou.new -mindepth 1 -maxdepth 1 -type d | head -n1)
rm -rf meitou && mv "$top" meitou && rm -rf meitou.new "$DL/meitou.zip"
# What only a drawing game uses (same list as the upstream server image).
rm -f meitou/libnvidia-ngx-dlss.so.* meitou/libmeitou_ngx.so meitou/libamd_fidelityfx_vk.so meitou/meitou-viewer*
chmod +x meitou/MeitouClient
# The game writes its logs next to its executable: keep them in the data folder.
mkdir -p data/logs
for log in log.txt log_actions.txt log_dialogue.txt; do
    ln -sfn "/home/container/data/logs/$log" "meitou/$log"
done
echo "$TAG" > meitou/VERSION

mkdir -p bin
curl -fsSL --retry 3 "https://github.com/gorcon/rcon-cli/releases/download/v${RCON_VERSION}/rcon-${RCON_VERSION}-amd64_linux.tar.gz" \
    | tar -xz -C "$DL"
install -m 755 "$DL/rcon-${RCON_VERSION}-amd64_linux/rcon" bin/rcon
# jq reads the Steam Workshop answers in start.sh.
curl -fsSL --retry 3 -o bin/jq "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-amd64"
chmod 755 bin/jq
# SteamCMD downloads Workshop mod updates at each start (anonymous: Kenshi's Workshop is public).
# It updates itself on first run, inside the server volume.
mkdir -p steamcmd
curl -fsSL --retry 3 https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz | tar -xz -C steamcmd
rm -rf "$DL"

cat > start.sh <<'START_SH'
@@START_SH@@
START_SH
chmod +x start.sh
echo "Meitou $TAG installed"
