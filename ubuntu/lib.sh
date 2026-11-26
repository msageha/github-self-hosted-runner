# shellcheck shell=bash disable=SC2034
# gha-runner-slot.sh・build-image.sh が source する、設定の読み込みと共通の値。
# 設定と鍵は ~/.config/gha-runner/ に置く (README「セットアップ」)。
# SC2034: ここで定義する変数は source する script が使うので、このファイル単体では未使用に見える

conf=$HOME/.config/gha-runner
# shellcheck source=config.example
source "$conf/config"
: "${GHA_ORG:?set GHA_ORG in $conf/config}"
: "${GHA_RUNNER_LABELS:?set GHA_RUNNER_LABELS in $conf/config}"
: "${GHA_RUNNER_GROUP_ID:?set GHA_RUNNER_GROUP_ID in $conf/config}"
: "${GHA_JOB_CPU:?set GHA_JOB_CPU in $conf/config}"
: "${GHA_JOB_MEMORY_MB:?set GHA_JOB_MEMORY_MB in $conf/config}"
# 配置先では common/ と同じディレクトリに置く (README「セットアップ」)
# shellcheck source=../common/github-app.sh
source "$(dirname "${BASH_SOURCE[0]}")/github-app.sh"

# job を実行するコンテナの image (build-image.sh が作る)
image=gha-runner
