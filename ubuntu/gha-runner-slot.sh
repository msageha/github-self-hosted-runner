#!/bin/bash
# GitHub Actions の job を 1 件だけ、使い捨ての sysbox のコンテナで実行する。
# systemd の timer が終了のたびに起動し直すので、1 回の実行でコンテナの作成から削除までを行う。
# 使い方: gha-runner-slot.sh <slot 番号>
set -euo pipefail

slot=${1:?usage: gha-runner-slot.sh <slot>}
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"
container=gha-runner-$slot
# slot ごとに別の bridge にして、ほかの slot の job と L2 でもつながらないようにする
network=gha-runner-$slot
# コンテナ 1 つが job 中に書き込む分 (中の Docker の image・build の成果物) を残す
min_free_gb=20
permissions='{"organization_self_hosted_runners": "write"}'

runner_id=

cleanup() {
	docker rm -f "$container" >/dev/null 2>&1 || true
	# JIT の runner は job を終えると自分で登録を消すが、job を受ける前に終わると offline のまま残るので、常に消しておく。
	# 消えていれば 404 になる。job が 1 時間を超えると最初の token は切れているので取り直す
	if [ -n "$runner_id" ] && token=$(installation_token "$permissions"); then
		github DELETE "/orgs/$GHA_ORG/actions/runners/$runner_id" "$token" >/dev/null 2>&1 || true
	fi
}
trap cleanup EXIT

# 前回の実行が途中で止まって残ったコンテナを消す
docker rm -f "$container" >/dev/null 2>&1 || true
docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null

# コンテナの書き込みは /var/lib/docker に、中の Docker の image は /var/lib/sysbox に入る。どちらも既定では root の filesystem
free_gb=$(df -BG --output=avail /var/lib | awk 'NR == 2 {print int($1)}')
if [ "$free_gb" -lt "$min_free_gb" ]; then
	echo "free disk ${free_gb}GB is below ${min_free_gb}GB; not accepting a job"
	sleep 300
	exit 1
fi

# 名前は gha-ubuntu- で始める。macOS の build-golden.sh は名前の prefix gha-runner-<slot>- で自分の runner を選んで消すので、
# 同じ organization の Ubuntu の runner がそれに一致しないようにする
token=$(installation_token "$permissions")
jit=$(github POST "/orgs/$GHA_ORG/actions/runners/generate-jitconfig" "$token" \
	-d "$(jq -n --arg name "gha-ubuntu-$(hostname -s)-$slot-$(date +%Y%m%d%H%M%S)" --argjson labels "$GHA_RUNNER_LABELS" \
		--argjson group "$GHA_RUNNER_GROUP_ID" \
		'{name: $name, runner_group_id: $group, labels: $labels, work_folder: "_work"}')")
runner_id=$(jq -r .runner.id <<<"$jit")
echo "registered runner $(jq -r .runner.name <<<"$jit") (id $runner_id)"

# JIT の runner は job を 1 件終えると終了する。config は docker のコマンドラインに出さず stdin で渡す。
# --init: runner と job が残した子プロセスを回収する。
# --pull never: image は build-image.sh が VM で作るもので、無いときに registry の同名の image を取りに行かない
jq -r .encoded_jit_config <<<"$jit" | docker run --rm -i --init --pull never --name "$container" --runtime=sysbox-runc \
	--network "$network" --cpus "$GHA_JOB_CPU" --memory "${GHA_JOB_MEMORY_MB}m" "$image"
echo "runner exited"
