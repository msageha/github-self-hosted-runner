# shellcheck shell=bash disable=SC2154
# macOS と Ubuntu の runner の lib.sh が source する、GitHub App での GitHub API の呼び出し。
# source する側が、設定のディレクトリ conf (app-id と app.pem を置く) と GHA_ORG を先に定める。
# SC2154: conf は source する側が定めるので、このファイル単体では未定義に見える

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
	local permissions=$1 body now header payload jwt installation_id
	# permissions を省いた request は App のすべての権限の token を返すので、body を作れなければ止める
	body=$(jq -n --argjson permissions "$permissions" '{permissions: $permissions}') || return
	now=$(date +%s)
	header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
	payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$(cat "$conf/app-id")" | b64url)
	jwt="$header.$payload.$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$conf/app.pem" | b64url)"
	installation_id=$(github GET "/orgs/$GHA_ORG/installation" "$jwt" | jq -er .id) || return
	github POST "/app/installations/$installation_id/access_tokens" "$jwt" -d "$body" | jq -er .token
}

# organization から runner の登録を消す。既に消えている (404) ときは成功として扱い、curl の error message も出さない。
# ほかの失敗は、消せずに残った runner を探せるよう ID と HTTP status (接続できなければ 000) を標準エラーに出し、非 0 で返す
# 使い方: delete_runner <runner の ID> <token>
delete_runner() {
	local id=$1 token=$2 status
	status=$(github DELETE "/orgs/$GHA_ORG/actions/runners/$id" "$token" -o /dev/null -w '%{http_code}' 2>/dev/null) && return
	local curl_status=$?
	[ "$status" = 404 ] && return
	echo "failed to delete runner $id (HTTP $status, curl exit $curl_status)" >&2
	return 1
}
