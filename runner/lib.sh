# shellcheck shell=bash disable=SC2034
# gha-runner-slot.sh・build-golden.sh・install-launch-agents.sh が source する、設定の読み込みと GitHub API の呼び出し。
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

# GitHub API を呼ぶ。token は ps で見える curl の引数に出さず、header をファイル記述子で渡す
# 使い方: github <method> <path> <token> [curl の追加の引数]
github() {
	local method=$1 path=$2 auth=$3
	shift 3
	curl -fsS --max-time 60 -X "$method" -H "Accept: application/vnd.github+json" \
		-H "X-GitHub-Api-Version: 2022-11-28" -H @<(printf 'Authorization: Bearer %s\n' "$auth") \
		"$@" "https://api.github.com$path"
}

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# GitHub App の installation token (有効期限 1 時間) を標準出力に出す。
# 引数は token に付ける権限 (JSON の object)。App の権限のうち、呼び出し元が使う分だけに絞る
installation_token() {
	local permissions=$1 now header payload jwt installation_id
	now=$(date +%s)
	header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
	payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$(cat "$conf/app-id")" | b64url)
	jwt="$header.$payload.$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$conf/app.pem" | b64url)"
	installation_id=$(github GET "/orgs/$GHA_ORG/installation" "$jwt" | jq -r .id)
	github POST "/app/installations/$installation_id/access_tokens" "$jwt" \
		-d "$(jq -n --argjson permissions "$permissions" '{permissions: $permissions}')" | jq -r .token
}
