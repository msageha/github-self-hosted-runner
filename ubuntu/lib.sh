# shellcheck shell=bash disable=SC2034
# gha-runner-slot.sh・build-image.sh が source する、設定の読み込みと共通の値。
# SC2034: ここで定義する変数は source する script が使うので、このファイル単体では未使用に見える

# shellcheck source=../common/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common/lib.sh"
: "${GHA_JOB_CPU:?set GHA_JOB_CPU in $conf/config}"
: "${GHA_JOB_MEMORY_MB:?set GHA_JOB_MEMORY_MB in $conf/config}"

# job を実行するコンテナの image (build-image.sh が作る)
image=gha-runner
