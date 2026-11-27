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
# ServerAlive: VM が応答しなくなった ssh を 5 分で切り、launchd の再起動に任せる
ssh_opts=(-i "$conf/vm_ed25519" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
	-o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=10)

runner_id=

log() { echo "$(date '+%F %T') [slot $slot] $*"; }

# tart exec は応答しない guest agent を、ssh は応答したまま止まった VM のコマンドを待ち続けるので、全体の待ち時間を切る。
# macOS 26 には timeout(1) が無いので perl の alarm を使う
# 使い方: with_timeout <秒> <コマンド>...
with_timeout() {
	perl -e 'alarm shift; exec @ARGV or die "exec $ARGV[0]: $!\n"' "$@"
}

cleanup() {
	tart stop "$vm" >/dev/null 2>&1 || true
	tart delete "$vm" >/dev/null 2>&1 || true
	# JIT の runner は job を終えると自分で登録を消すが、job を受ける前に終わると offline のまま残るので、常に消しておく
	if [ -n "$runner_id" ]; then
		delete_runner "$runner_id" || true
	fi
}
trap cleanup EXIT

# 前回の実行が途中で止まって残った VM を消す
tart stop "$vm" >/dev/null 2>&1 || true
tart delete "$vm" >/dev/null 2>&1 || true

free_gb=$(df -g "$HOME" | awk 'NR == 2 {print $4}')
if [ "$free_gb" -lt "$min_free_gb" ]; then
	log "free disk ${free_gb}GB is below ${min_free_gb}GB; not accepting a job"
	sleep 300
	exit 1
fi

tart clone "$golden" "$vm"
# golden image は macOS の image の既定の CPU 数とメモリのままなので、VM ごとに config の値にする
tart set "$vm" --cpu "$GHA_VM_CPU" --memory "$GHA_VM_MEMORY_MB"
tart_log=$HOME/Library/Logs/gha-runner-$slot.tart.log
# tart のログは実行をまたいで追記するので、この実行の出力の始まりを記す
log "tart run $vm" >>"$tart_log"
# --no-clipboard: host の clipboard を job から読み書きさせない
tart run --no-graphics --no-clipboard --no-audio --net-softnet "$vm" >>"$tart_log" 2>&1 &
tart_pid=$!

# tart exec は、VM の自動 login の後に起動する guest agent が受ける
ready=
for _ in $(seq 60); do
	with_timeout 10 tart exec "$vm" true 2>/dev/null && ready=1 && break
	# VM が起動できなかったとき (softnet の sudo の不備・VM の台数の上限等) に、guest agent を待ち続けない
	if ! kill -0 "$tart_pid" 2>/dev/null; then
		log "tart run exited; see $tart_log"
		exit 1
	fi
	sleep 3
done
if [ -z "$ready" ]; then
	log "guest agent in $vm did not become ready"
	exit 1
fi
with_timeout 30 tart exec -i "$vm" sh -c 'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >>~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys' \
	<"$conf/vm_ed25519.pub"
ip=$(tart ip --wait 180 "$vm")
# tart exec (2.42.0) は通常ファイルの stdin を送る前にすべてメモリに読むので、tarball は ssh で送る。
# image に入っている ~/actions-runner (版の違う runner) と混ぜないよう、別のディレクトリに展開する
with_timeout 300 ssh "${ssh_opts[@]}" "admin@$ip" 'mkdir ~/gha-runner && tar -xzf - -C ~/gha-runner' <"$runner_tarball_file"

jit=$(register_runner "$slot")
runner_id=$(jq -er .runner.id <<<"$jit")
log "registered runner $(jq -r .runner.name <<<"$jit") (id $runner_id) on $ip"

# JIT の runner は job を 1 件終えると終了する。時間の上限を決められない job は、応答しなくなった VM を
# ServerAlive で検出できる ssh で動かす (tart exec は待ち続ける)。
# config は VM の中の shell で展開する (host のコマンドラインに出さず stdin で渡す) ので single quote にする
# shellcheck disable=SC2016
jq -r .encoded_jit_config <<<"$jit" | ssh "${ssh_opts[@]}" "admin@$ip" 'read -r config && cd ~/gha-runner && ./run.sh --jitconfig "$config"'
log "runner exited"
