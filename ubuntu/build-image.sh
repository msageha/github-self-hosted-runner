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

release=$(curl -fsS --max-time 60 https://api.github.com/repos/actions/runner/releases/latest)
runner_asset=$(jq --arg arch "$arch" '.assets[] | select(.name | test("^actions-runner-linux-\($arch)-[0-9.]+\\.tar\\.gz$"))' <<<"$release")
runner_url=$(jq -r .browser_download_url <<<"$runner_asset")
runner_sha256=$(jq -r '.digest | sub("^sha256:"; "")' <<<"$runner_asset")

# --pull と --no-cache: ubuntu の image と apt の package の更新 (security fix) を取り込む。
# cache を使うと、Dockerfile と build arg が変わらない限り apt-get の層が前のまま再利用される
docker build --pull --no-cache --build-arg RUNNER_URL="$runner_url" --build-arg RUNNER_SHA256="$runner_sha256" -t "$image" "$dir"
echo "built $image with $(jq -r .tag_name <<<"$release")"
