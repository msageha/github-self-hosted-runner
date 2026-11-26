#!/bin/bash
# GitHub Actions の job を 1 件だけ、使い捨ての tart VM で実行する。
# launchd (KeepAlive) が終了のたびに起動し直すので、1 回の実行で VM の作成から削除までを行う。
# 使い方: gha-runner-slot.sh <slot 番号>
set -euo pipefail

slot=${1:?usage: gha-runner-slot.sh <slot>}
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
vm=gha-runner-$slot
# VM 1 台が job 中に書き込む分 (DerivedData・Gradle・simulator) を残す
min_free_gb=30

runner_id=

log() { echo "$(date '+%F %T') [slot $slot] $*"; }

# build-golden.sh が golden image を作り直している間は、VM を消して終わる。
# build-golden.sh は VM が無くなるのを待つので、launchd が起動し直す間隔を空ける sleep の前に消す
exit_if_paused() {
	if [ "$slot" = "$pause_slot" ] && [ -e "$pause_file" ]; then
		log "paused while the golden image is rebuilt"
		tart delete "$vm" >/dev/null 2>&1 || true
		sleep 60
		exit 0
	fi
}

cleanup() {
	tart stop "$vm" >/dev/null 2>&1 || true
	tart delete "$vm" >/dev/null 2>&1 || true
	if [ "$slot" = "$pause_slot" ]; then
		rm -f "$pause_runner_id_file"
	fi
	# JIT の runner は job を終えると自分で登録を消すが、job を受ける前に終わると offline のまま残るので、常に消しておく
	if [ -n "$runner_id" ]; then
		delete_runner "$runner_id" || true
	fi
}
trap cleanup EXIT

# 前回の実行が途中で止まって残った VM を消す
tart stop "$vm" >/dev/null 2>&1 || true
tart delete "$vm" >/dev/null 2>&1 || true

exit_if_paused

free_gb=$(df -g "$HOME" | awk 'NR == 2 {print $4}')
if [ "$free_gb" -lt "$min_free_gb" ]; then
	log "free disk ${free_gb}GB is below ${min_free_gb}GB; not accepting a job"
	sleep 300
	exit 1
fi

tart clone "$golden" "$vm"
# build-golden.sh は印を付けた後、この VM が無くなるのを待ってから自分の VM を起動する。
# clone の前の確認だけだと、確認から clone までの間に印が付いたとき、VM が同時に 3 台になる
exit_if_paused
tart run "${tart_run_opts[@]}" "$vm" >>"$HOME/Library/Logs/gha-runner-$slot.tart.log" 2>&1 &
ip=$(tart ip --wait 180 "$vm")

# もう 1 台が build で CPU を使い切っていると、起動直後の VM の sshd は banner を返すまでに 5 秒以上かかる
ready=
for _ in $(seq 20); do
	ssh "${ssh_opts[@]}" "admin@$ip" true 2>/dev/null && ready=1 && break
	sleep 3
done
if [ -z "$ready" ]; then
	log "ssh to $vm ($ip) did not become ready"
	exit 1
fi

jit=$(register_runner "$slot")
runner_id=$(jq -er .runner.id <<<"$jit")
if [ "$slot" = "$pause_slot" ]; then
	# rename で置き換え、書きかけの空のファイルを build-golden.sh に読ませない
	echo "$runner_id" >"$pause_runner_id_file.tmp"
	mv "$pause_runner_id_file.tmp" "$pause_runner_id_file"
fi
log "registered runner $(jq -r .runner.name <<<"$jit") (id $runner_id) on $ip"

# JIT の runner は job を 1 件終えると終了する。
# config は VM の中の shell で展開する (host のコマンドラインに出さず stdin で渡す) ので single quote にする
# shellcheck disable=SC2016
jq -r .encoded_jit_config <<<"$jit" | ssh "${ssh_opts[@]}" "admin@$ip" 'read -r config && cd ~/actions-runner && ./run.sh --jitconfig "$config"'
log "runner exited"
