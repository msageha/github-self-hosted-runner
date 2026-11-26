# shellcheck shell=bash disable=SC2034
# gha-runner-slot.sh・build-golden.sh・install-launch-agents.sh が source する、設定の読み込みと共通の値。
# 設定と鍵は ~/.config/gha-runner/ に置く (README「セットアップ」)。
# SC2034: ここで定義する変数は source する script が使うので、このファイル単体では未使用に見える

# tart は PATH の softnet を sudo で起動する。sudo を許可した root の持ち物の /usr/local/sbin/softnet を、
# ユーザーが書き換えられる Homebrew の softnet より先に見つけさせる (README「セットアップ」)
export PATH=/usr/local/sbin:/opt/homebrew/bin:$PATH

conf=$HOME/.config/gha-runner
# shellcheck source=config.example
source "$conf/config"
: "${GHA_ORG:?set GHA_ORG in $conf/config}"
: "${GHA_RUNNER_LABELS:?set GHA_RUNNER_LABELS in $conf/config}"
: "${GHA_RUNNER_GROUP_ID:?set GHA_RUNNER_GROUP_ID in $conf/config}"
: "${GHA_BASE_IMAGE:?set GHA_BASE_IMAGE in $conf/config}"
: "${GHA_VM_CPU:?set GHA_VM_CPU in $conf/config}"
: "${GHA_VM_MEMORY_MB:?set GHA_VM_MEMORY_MB in $conf/config}"
: "${GHA_LAUNCHD_BASH:?set GHA_LAUNCHD_BASH in $conf/config}"
# 配置先では common/ と同じディレクトリに置く (README「セットアップ」)
# shellcheck source=../common/github-app.sh
source "$(dirname "${BASH_SOURCE[0]}")/github-app.sh"

# runner の VM の元になる tart の VM
golden=gha-golden
# build-golden.sh が作り直しの間に止める slot の印。macOS の VM は同時に 2 台までなので、golden image を作る VM の枠を空ける
pause_slot=2
pause_file=$HOME/Library/Caches/gha-runner/pause-slot-$pause_slot
# --no-clipboard: host の clipboard を job から読み書きさせない
tart_run_opts=(--no-graphics --no-clipboard --no-audio --net-softnet)
# ServerAlive: VM が応答しなくなった ssh を 5 分で切り、launchd の再起動に任せる
ssh_opts=(-i "$conf/vm_ed25519" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
	-o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=10)
