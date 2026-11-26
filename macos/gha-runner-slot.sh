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
permissions='{"organization_self_hosted_runners": "write"}'

runner_id=

log() { echo "$(date '+%F %T') [slot $slot] $*"; }

cleanup() {
	tart stop "$vm" >/dev/null 2>&1 || true
	tart delete "$vm" >/dev/null 2>&1 || true
	# JIT の runner は job を終えると自分で登録を消すが、job を受ける前に終わると offline のまま残るので、常に消しておく。
	# 消えていれば 404 になる。job が 1 時間を超えると最初の token は切れているので取り直す
	if [ -n "$runner_id" ] && token=$(installation_token "$permissions"); then
		github DELETE "/orgs/$GHA_ORG/actions/runners/$runner_id" "$token" >/dev/null 2>&1 || true
	fi
}
trap cleanup EXIT

# 前回の実行が途中で止まって残った VM を消す
tart stop "$vm" >/dev/null 2>&1 || true
tart delete "$vm" >/dev/null 2>&1 || true

if [ "$slot" = "$pause_slot" ] && [ -e "$pause_file" ]; then
	log "paused while the golden image is rebuilt"
	sleep 60
	exit 0
fi

free_gb=$(df -g "$HOME" | awk 'NR == 2 {print $4}')
if [ "$free_gb" -lt "$min_free_gb" ]; then
	log "free disk ${free_gb}GB is below ${min_free_gb}GB; not accepting a job"
	sleep 300
	exit 1
fi

tart clone "$golden" "$vm"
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

token=$(installation_token "$permissions")
jit=$(github POST "/orgs/$GHA_ORG/actions/runners/generate-jitconfig" "$token" \
	-d "$(jq -n --arg name "$vm-$(date +%Y%m%d%H%M%S)" --argjson labels "$GHA_RUNNER_LABELS" \
		--argjson group "$GHA_RUNNER_GROUP_ID" \
		'{name: $name, runner_group_id: $group, labels: $labels, work_folder: "_work"}')")
runner_id=$(jq -r .runner.id <<<"$jit")
log "registered runner $(jq -r .runner.name <<<"$jit") (id $runner_id) on $ip"

# JIT の runner は job を 1 件終えると終了する。
# config は VM の中の shell で展開する (host のコマンドラインに出さず stdin で渡す) ので single quote にする
# shellcheck disable=SC2016
jq -r .encoded_jit_config <<<"$jit" | ssh "${ssh_opts[@]}" "admin@$ip" 'read -r config && cd ~/actions-runner && ./run.sh --jitconfig "$config"'
log "runner exited"
