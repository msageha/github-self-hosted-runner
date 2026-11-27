#!/bin/bash
# job のコンテナの中で runner ユーザーとして動き、コンテナ専用の dockerd を起動してから JIT の runner を実行する。
# JIT config は gha-runner-slot.sh から stdin で 1 行受け取る。
set -euo pipefail

read -r config

sudo sh -c 'dockerd >/var/log/dockerd.log 2>&1' &
dockerd_pid=$!
# timeout: socket を開いた後に応答しない dockerd を待ち続けない
ready=
for _ in $(seq 30); do
	timeout 5 docker info >/dev/null 2>&1 && ready=1 && break
	# dockerd が起動できずに終わったら、docker info を試し続けずにログを出す
	kill -0 "$dockerd_pid" 2>/dev/null || break
	sleep 1
done
if [ -z "$ready" ]; then
	echo "dockerd did not start" >&2
	sudo cat /var/log/dockerd.log >&2
	exit 1
fi

# コンテナのプロセスは VM の ps にも出るので、config は引数でなく環境変数で渡す。runner は読んだ後に自分の環境から消す
ACTIONS_RUNNER_INPUT_JITCONFIG=$config exec ./run.sh
