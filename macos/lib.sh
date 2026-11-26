# shellcheck shell=bash disable=SC2034
# gha-runner-slot.sh・build-golden.sh・install-launch-agents.sh が source する、設定の読み込みと共通の値。
# SC2034: ここで定義する変数は source する script が使うので、このファイル単体では未使用に見える

# tart は PATH の softnet を sudo で起動する。sudo を許可した root の持ち物の /usr/local/sbin/softnet を、
# ユーザーが書き換えられる Homebrew の softnet より先に見つけさせる (README「セットアップ」)
export PATH=/usr/local/sbin:/opt/homebrew/bin:$PATH

# shellcheck source=../common/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common/lib.sh"
: "${GHA_BASE_IMAGE:?set GHA_BASE_IMAGE in $conf/config}"
: "${GHA_VM_CPU:?set GHA_VM_CPU in $conf/config}"
: "${GHA_VM_MEMORY_MB:?set GHA_VM_MEMORY_MB in $conf/config}"
: "${GHA_LAUNCHD_BASH:?set GHA_LAUNCHD_BASH in $conf/config}"

# runner の VM の元になる tart の VM
golden=gha-golden
# slot と build-golden.sh の状態のファイル (印・ロック・runner の ID) を置く場所
state_dir=$HOME/Library/Caches/gha-runner
mkdir -p "$state_dir"
# build-golden.sh が作り直しの間に止める slot と、その印。macOS の VM は同時に 2 台までなので、golden image を作る VM の枠を空ける
pause_slot=2
pause_file=$state_dir/pause-slot-$pause_slot
# 止める slot が登録した runner の ID。build-golden.sh が、job を受けていなければ登録を消して slot を終わらせる
pause_runner_id_file=$state_dir/runner-id-$pause_slot
# --no-clipboard: host の clipboard を job から読み書きさせない
tart_run_opts=(--no-graphics --no-clipboard --no-audio --net-softnet)
# ServerAlive: VM が応答しなくなった ssh を 5 分で切り、launchd の再起動に任せる
ssh_opts=(-i "$conf/vm_ed25519" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
	-o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=10)
