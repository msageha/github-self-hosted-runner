#!/bin/bash
# job を実行するコンテナの image を、最新の runner と ubuntu の image で作り直す。
# 実行中の job のコンテナは古い image のまま最後まで動き、次の job から新しい image を使う。
set -euo pipefail

dir=$(dirname "$0")
# shellcheck source=lib.sh
source "$dir/lib.sh"

case $(uname -m) in
x86_64) arch=x64 ;;
aarch64) arch=arm64 ;;
*)
	echo "unsupported architecture: $(uname -m)" >&2
	exit 1
	;;
esac

runner=$(runner_tarball "linux-$arch")
read -r runner_url runner_sha256 <<<"$runner"

# --pull と --no-cache: ubuntu の image と apt の package の更新 (security fix) を取り込む。
# cache を使うと、Dockerfile と build arg が変わらない限り apt-get の層が前のまま再利用される
docker build --pull --no-cache --build-arg RUNNER_URL="$runner_url" --build-arg RUNNER_SHA256="$runner_sha256" -t "$image" "$dir"
echo "built $image with ${runner_url##*/}"
