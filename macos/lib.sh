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

# build-golden.sh が作り、slot が job ごとに VM に複製する tart の VM と、VM の中で展開する runner の tarball
golden=gha-golden
runner_tarball_file="$HOME/Library/Application Support/gha-runner/actions-runner.tar.gz"
