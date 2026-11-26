#!/bin/bash
# runner の VM の元になる golden image (tart の VM gha-golden) を、最新の runner と指定の macOS の image で作り直す。
# job が使うツールは、各リポジトリの workflow が job の中で入れる。
# 使い方: build-golden.sh [OCI image]  (省略すると config の GHA_BASE_IMAGE)
set -euo pipefail

# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
image=${1:-$GHA_BASE_IMAGE}
new=$golden-new
old=$golden-old
# 作り直しの間も止めない slot の VM が job を実行できるよう、新しい golden image の分 (10〜15GB) に加えて残す
min_free_gb=45
permissions='{"organization_self_hosted_runners": "write"}'

# 二重に起動すると、互いの VM と slot の印を消し合うので、1 つだけにする。
# 強制終了で残ったときは、ほかに実行中でないことを確かめてから消す
lock=$HOME/Library/Caches/gha-runner/build-golden.lock
mkdir -p "$(dirname "$lock")"
if ! mkdir "$lock" 2>/dev/null; then
	echo "another build-golden.sh is running (remove $lock if it is not)" >&2
	exit 1
fi

cleanup() {
	tart stop "$new" >/dev/null 2>&1 || true
	tart delete "$new" >/dev/null 2>&1 || true
	# 置き換えの途中で止まったら、退避した古い golden image を戻す
	if ! tart get "$golden" >/dev/null 2>&1 && tart get "$old" >/dev/null 2>&1; then
		tart rename "$old" "$golden" || true
	fi
	# VM を止めてから slot を再開させる
	rm -f "$pause_file"
	rmdir "$lock"
}
trap cleanup EXIT

free_gb=$(df -g "$HOME" | awk 'NR == 2 {print $4}')
if [ "$free_gb" -lt "$min_free_gb" ]; then
	echo "free disk ${free_gb}GB is below ${min_free_gb}GB" >&2
	exit 1
fi

touch "$pause_file"
echo "waiting for slot $pause_slot to finish its current job"
while tart list --format json | jq -e --arg vm "gha-runner-$pause_slot" 'any(.[]; .Name == $vm and .Running)' >/dev/null; do
	# 印を付ける前に登録した runner は、job が来るまで VM を止めないので、job を実行していない登録を消して終わらせる。
	# 一覧を取ってから消すまでの間に job が割り当てられると、その job は runner を失って失敗する
	token=$(installation_token "$runner_permissions")
	for id in $(github GET "/orgs/$GHA_ORG/actions/runners?per_page=100" "$token" |
		jq -r --arg prefix "gha-runner-$pause_slot-" '.runners[] | select((.name | startswith($prefix)) and (.busy | not)) | .id'); do
		delete_runner "$id" || true
	done
	sleep 30
done

release=$(curl -fsS --max-time 60 https://api.github.com/repos/actions/runner/releases/latest)
runner_asset=$(jq '.assets[] | select(.name | test("osx-arm64"))' <<<"$release")
runner_url=$(jq -r .browser_download_url <<<"$runner_asset")
runner_sha256=$(jq -r '.digest | sub("^sha256:"; "")' <<<"$runner_asset")

tart delete "$new" >/dev/null 2>&1 || true
tart clone "$image" "$new"
tart set "$new" --cpu "$GHA_VM_CPU" --memory "$GHA_VM_MEMORY_MB"
tart run "${tart_run_opts[@]}" "$new" >/dev/null 2>&1 &
ip=$(tart ip --wait 180 "$new")
for _ in $(seq 60); do
	tart exec "$new" true 2>/dev/null && break
	sleep 3
done
tart exec "$new" sh -c "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$(cat "$conf/vm_ed25519.pub")' >>~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"

# sync: 直後の tart stop は guest の終了を待ちきれずに VM を止めることがあり、
# disk に書き出されていない runner のファイルが golden image から欠ける
ssh -n "${ssh_opts[@]}" "admin@$ip" "mkdir -p ~/actions-runner &&
	curl -fsSL -o /tmp/actions-runner.tar.gz '$runner_url' &&
	echo '$runner_sha256  /tmp/actions-runner.tar.gz' | shasum -a 256 -c - &&
	tar -xzf /tmp/actions-runner.tar.gz -C ~/actions-runner &&
	rm /tmp/actions-runner.tar.gz &&
	sync"
tart stop "$new"

# 古い golden image は新しいものに置き換わってから消す。置き換えの瞬間に clone しようとした slot は失敗するが、
# launchd が 30 秒後に起動し直す
tart delete "$old" >/dev/null 2>&1 || true
if tart get "$golden" >/dev/null 2>&1; then
	tart rename "$golden" "$old"
fi
tart rename "$new" "$golden"
tart delete "$old" >/dev/null 2>&1 || true
echo "rebuilt $golden from $image"
