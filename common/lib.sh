# shellcheck shell=bash
# macOS と Ubuntu の lib.sh が source する、設定の読み込みと、GitHub App での runner の登録・削除。
# 設定と鍵は ~/.config/gha-runner/ に置く (各 OS の README「セットアップ」)。

conf=$HOME/.config/gha-runner
# config の雛形は各 OS の config.example で、OS ごとの値は各 OS の lib.sh が確かめる
# shellcheck source=/dev/null
source "$conf/config"
: "${GHA_ORG:?set GHA_ORG in $conf/config}"
: "${GHA_RUNNER_LABELS:?set GHA_RUNNER_LABELS in $conf/config}"
: "${GHA_RUNNER_GROUP_ID:?set GHA_RUNNER_GROUP_ID in $conf/config}"

# runner の登録と削除に要る、installation token の権限
runner_permissions='{"organization_self_hosted_runners": "write"}'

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
# 引数は token に付ける権限 (JSON の object)。App の権限のうち、呼び出し元が使う分だけに絞る。
# $(...) の中では set -e が効かないので、途中の失敗も非 0 の戻り値で返す。
# 呼び出し元は API の引数に直接埋め込まず、token=$(installation_token ...) と受けて失敗で止まる
installation_token() {
	local permissions=$1 body app_id now header payload jwt installation_id
	# permissions を省いた request は App のすべての権限の token を返すので、body を作れなければ止める
	body=$(jq -n --argjson permissions "$permissions" '{permissions: $permissions}') || return
	app_id=$(cat "$conf/app-id") || return
	now=$(date +%s)
	header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
	payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$app_id" | b64url) || return
	jwt="$header.$payload.$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$conf/app.pem" | b64url)" || return
	installation_id=$(github GET "/orgs/$GHA_ORG/installation" "$jwt" | jq -er .id) || return
	github POST "/app/installations/$installation_id/access_tokens" "$jwt" -d "$body" | jq -er .token
}

# config の label と runner group で JIT (job 1 件限り) の runner を登録し、
# generate-jitconfig の応答 (runner の ID と名前、runner に渡す encoded_jit_config) を JSON で標準出力に出す
# 使い方: register_runner <runner の名前>
register_runner() {
	local name=$1 body token
	body=$(jq -n --arg name "$name" --argjson labels "$GHA_RUNNER_LABELS" --argjson group "$GHA_RUNNER_GROUP_ID" \
		'{name: $name, runner_group_id: $group, labels: $labels, work_folder: "_work"}') || return
	token=$(installation_token "$runner_permissions") || return
	github POST "/orgs/$GHA_ORG/actions/runners/generate-jitconfig" "$token" -d "$body"
}

# organization から runner の登録を消す。既に消えている (404) ときは成功として扱い、curl の error message も出さない。
# ほかの失敗は、消せずに残った runner を探せるよう ID と原因 (HTTP status、接続できなければ 000) を標準エラーに出し、非 0 で返す。
# token は呼ぶたびに取る。job の後に消すとき、job が 1 時間を超えると登録したときの token は切れている
# 使い方: delete_runner <runner の ID>
delete_runner() {
	local id=$1 token status curl_status
	if ! token=$(installation_token "$runner_permissions"); then
		echo "failed to delete runner $id (cannot get an installation token)" >&2
		return 1
	fi
	status=$(github DELETE "/orgs/$GHA_ORG/actions/runners/$id" "$token" -o /dev/null -w '%{http_code}' 2>/dev/null) && return
	curl_status=$?
	[ "$status" = 404 ] && return
	echo "failed to delete runner $id (HTTP $status, curl exit $curl_status)" >&2
	return 1
}
