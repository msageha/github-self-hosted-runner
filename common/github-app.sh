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
