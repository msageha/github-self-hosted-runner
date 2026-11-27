#!/bin/bash
# slot が job ごとに複製する golden image (tart の VM gha-golden) を指定の macOS の image から作り直し、
# VM の中で展開する最新の runner の tarball を取る。VM は起動しないので、実行中の slot は止めない。
# 使い方: build-golden.sh [OCI image]  (省略すると config の GHA_BASE_IMAGE)
set -euo pipefail

# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
image=${1:-$GHA_BASE_IMAGE}

runner=$(runner_tarball osx-arm64)
read -r runner_url runner_sha256 <<<"$runner"
# 照合してから rename で置き換え、slot に書きかけや照合前の tarball を読ませない
mkdir -p "$(dirname "$runner_tarball_file")"
tmp=$(mktemp "$runner_tarball_file.XXXXXX")
trap 'rm -f "$tmp"' EXIT
curl -fsSL --max-time 600 -o "$tmp" "$runner_url"
echo "$runner_sha256  $tmp" | shasum -a 256 -c - >/dev/null
mv "$tmp" "$runner_tarball_file"

# clone は local の cache に同じ tag の image があれば registry を見ないので、pull で tag が指す image の更新を取り込む
tart pull "$image"
# --overwrite は、slot の clone と同じ tart の lock の中で golden image を一度に置き換える (消してから作り直すと、その間の clone が失敗する)
tart clone --overwrite "$image" "$golden"
echo "rebuilt $golden from $image with ${runner_url##*/}"
