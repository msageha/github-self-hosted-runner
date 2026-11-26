#!/bin/bash
# golden image の VM の中で admin として実行し、job が毎回ダウンロードするものを焼き込む。
# build-golden.sh が ~/seed/<repo>/ に各リポジトリの mise と Gemfile の設定を、リポジトリの中と同じパスで送ってから呼ぶ。
# 使い方: provision.sh <runner の tarball の URL> <その sha256>
set -euo pipefail

runner_url=$1
runner_sha256=$2

mkdir -p ~/actions-runner
curl -fsSL -o /tmp/actions-runner.tar.gz "$runner_url"
echo "$runner_sha256  /tmp/actions-runner.tar.gz" | shasum -a 256 -c -
tar -xzf /tmp/actions-runner.tar.gz -C ~/actions-runner
rm /tmp/actions-runner.tar.gz

# ここで入れる mise はツールの焼き込みにだけ使う。job では mise-action が workflow で pin した版を入れ直す
curl -fsSL https://mise.run | sh
export PATH=$HOME/.local/bin:$PATH

# CI=1 で、mise.toml の postinstall にある手元向けの処理 (bundle install 等) を CI と同じく飛ばす
export CI=1
# 一覧は fd 3 から読み、mise install 等が stdin を読んでも一覧を食わないようにする
while IFS= read -r -d '' -u 3 config; do
	dir=$(dirname "$config")
	(
		cd "$dir"
		mise trust --yes
		mise install
		# Android の build が使う SDK の license と platform-tools
		if mise which sdkmanager >/dev/null 2>&1; then
			# パイプにすると、sdkmanager が読み終えた後に yes が SIGPIPE で終わり、pipefail で失敗扱いになる
			mise exec -- sdkmanager --licenses < <(yes) >/dev/null
			mise exec -- sdkmanager platform-tools
		fi
		if mise which flutter >/dev/null 2>&1; then
			mise exec -- flutter precache --ios --android
		fi
	)
done 3< <(find ~/seed \( -name mise.toml -o -name .mise.toml -o -name .tool-versions \) -print0)

# gem は mise の ruby で入れる。native extension の build に SDKROOT が要る
SDKROOT=$(xcrun --show-sdk-path --sdk macosx)
export SDKROOT
while IFS= read -r -d '' -u 3 gemfile; do
	(
		cd "$(dirname "$gemfile")"
		if mise which ruby >/dev/null 2>&1; then
			mise exec -- bundle install
		else
			echo "skip $gemfile: ruby is not managed by mise there"
		fi
	)
done 3< <(find ~/seed -name Gemfile -print0)

rm -rf ~/seed
