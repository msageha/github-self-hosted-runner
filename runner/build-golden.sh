#!/bin/bash
# runner の VM の元になる golden image (tart の VM gha-golden) を作り直す。
# macOS の self-hosted runner を使うリポジトリの mise のツールと gem を、各リポジトリの default branch の版で焼き込む。
# 使い方: build-golden.sh [OCI image]  (省略すると config の GHA_BASE_IMAGE)
set -euo pipefail

# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
image=${1:-$GHA_BASE_IMAGE}
new=$golden-new
old=$golden-old
# 作り直しの間も止めない slot の VM が job を実行できるよう、新しい golden image の分 (10〜15GB) に加えて残す
min_free_gb=45
permissions='{"organization_self_hosted_runners": "write", "contents": "read"}'

# 二重に起動すると、互いの VM と slot の印を消し合うので、1 つだけにする。
# 強制終了で残ったときは、ほかに実行中でないことを確かめてから消す
lock=$HOME/Library/Caches/gha-runner/build-golden.lock
mkdir -p "$(dirname "$lock")"
if ! mkdir "$lock" 2>/dev/null; then
	echo "another build-golden.sh is running (remove $lock if it is not)" >&2
	exit 1
fi

# seed は各リポジトリの設定の写しで、焼き込み後は要らないうえ古くなるので、成否に関わらず消す
seed=$(mktemp -d)
cleanup() {
	rm -rf "$seed"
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
	token=$(installation_token "$permissions")
	for id in $(github GET "/orgs/$GHA_ORG/actions/runners?per_page=100" "$token" |
		jq -r --arg prefix "gha-runner-$pause_slot-" '.runners[] | select((.name | startswith($prefix)) and (.busy | not)) | .id'); do
		github DELETE "/orgs/$GHA_ORG/actions/runners/$id" "$token" >/dev/null 2>&1 || true
	done
	sleep 30
done

token=$(installation_token "$permissions")
api() { github GET "$1" "$token"; }
# パスを URL に埋め込まないよう、中身は tree から得た blob の SHA で取る
blob() { api "/repos/$GHA_ORG/$1/git/blobs/$2" | jq -r .content | base64 -d; }

page=1
while :; do
	repos=$(api "/installation/repositories?per_page=100&page=$page")
	[ "$(jq '.repositories | length' <<<"$repos")" -gt 0 ] || break
	# 空のリポジトリ (size 0) には tree が無い
	for repo in $(jq -r '.repositories[] | select((.archived | not) and .size > 0) | .name' <<<"$repos"); do
		tree=$(api "/repos/$GHA_ORG/$repo/git/trees/HEAD?recursive=1")
		if [ "$(jq -r .truncated <<<"$tree")" = true ]; then
			echo "tree of $repo is truncated; cannot collect its seed" >&2
			exit 1
		fi
		uses_macos=
		for sha in $(jq -r '.tree[] | select(.type == "blob" and (.path | test("^\\.github/workflows/[^/]+\\.ya?ml$"))) | .sha' <<<"$tree"); do
			workflow=$(blob "$repo" "$sha")
			# runs-on は 1 行の配列・複数行の配列・object のどれでも書けるので、label の語が両方あるかで判定する
			if grep -q 'self-hosted' <<<"$workflow" && grep -q 'macOS' <<<"$workflow"; then
				uses_macos=1
				break
			fi
		done
		[ -n "$uses_macos" ] || continue
		echo "seed: $repo"
		files=$(jq -r '.tree[] | select(.type == "blob" and (.path | test("(^|/)(\\.?mise\\.toml|mise\\.lock|\\.tool-versions|Gemfile|Gemfile\\.lock)$"))) | select(.path | test("(^|/)(node_modules|vendor)/") | not) | "\(.sha)\t\(.path)"' <<<"$tree")
		while IFS=$'\t' read -r sha path; do
			[ -n "$sha" ] || continue
			mkdir -p "$seed/$repo/$(dirname "$path")"
			blob "$repo" "$sha" >"$seed/$repo/$path"
		done <<<"$files"
	done
	page=$((page + 1))
done

release=$(api /repos/actions/runner/releases/latest)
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

scp -q -r "${ssh_opts[@]}" "$seed" "admin@$ip:seed"
scp -q "${ssh_opts[@]}" "$(dirname "$0")/provision.sh" "admin@$ip:provision.sh"
ssh -n "${ssh_opts[@]}" "admin@$ip" bash provision.sh "$runner_url" "$runner_sha256"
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
