# github-self-hosted-runner

GitHub Actions の self-hosted runner を、job ごとに使い捨てる環境で動かします。job が終わると実行環境ごと消すので、前の job のファイルや認証情報が次の job に残りません。runner は GitHub App で JIT (1 回限り) の登録を取り、job を 1 件だけ受けます。

| ディレクトリ | host | job の実行環境 |
| --- | --- | --- |
| [`macos/`](macos/README.md) | Apple silicon の Mac | [tart](https://tart.run/) の macOS の VM |
| [`ubuntu/`](ubuntu/README.md) | Proxmox VE 上の Ubuntu の VM | [sysbox](https://github.com/nestybox/sysbox) のコンテナ (job ごとに専用の dockerd を持つ) |
| `common/` | 両方 | 設定の読み込みと、GitHub App での runner の登録・削除。各 host には OS のディレクトリと並べて配る |

セットアップは、下の GitHub App と runner group を用意してから各ディレクトリの README に従います。runner は起動するとすぐ job を受けるので、runner group で使えるリポジトリを先に絞ります。

## GitHub App

runner は organization に登録します。個人アカウントのリポジトリには使えません。

organization に GitHub App を作ります (Settings → Developer settings → GitHub Apps → New GitHub App)。private key を持つ host は、App に付けたすべての権限の token を作れます。macOS と Ubuntu の両方を使うときは host ごとに App を作り、Ubuntu の App には Contents を付けません。

| 項目 | 値 |
| --- | --- |
| Webhook | Active を外す |
| Organization permissions | Self-hosted runners: Read and write |
| Repository permissions | Contents: Read-only (macOS の `build-golden.sh` が対象のリポジトリの設定を読む。Ubuntu の App には付けない) |
| Where can this GitHub App be installed? | Only on this account |

作ったら App ID を控え、private key を作って、organization に install します。private key と App ID は、各 host の `~/.config/gha-runner/` に置きます (各 README のセットアップ)。

## runner group

organization の runner group の設定 (Settings → Actions → Runner groups) で、runner を使えるリポジトリを決めます。public リポジトリでは、誰でも出せる PR の workflow が host で動くので、許可しないことを勧めます。

## 開発

commit 時の検査は [prek](https://prek.j178.dev/) で動かします。hook のツールは `.pre-commit-config.yaml` の各 repo の `rev` で版を固定し、prek が隔離環境に入れます。

```sh
brew install prek
prek install
```

| hook | 内容 |
| --- | --- |
| pre-commit-hooks | 行末の空白・末尾の改行・YAML / JSON / TOML の構文・shebang 等。main を checkout したままの commit を止める |
| shellcheck | `common/`・`macos/`・`ubuntu/` の script と `config.example` |
| typos | 英単語の typo |
| zizmor | workflow のセキュリティ監査 |
| gitleaks | staged の差分の secret |
| commitlint (`commit-msg`) | commit message が [Conventional Commits](https://www.conventionalcommits.org/) か |

CI (`.github/workflows/ci.yaml`) は、PR ごとに commit message と `no-commit-to-branch` を除く hook を全ファイルに実行し、gitleaks で全履歴の secret を検出します (commit 時の gitleaks は staged の差分しか見ないため)。
