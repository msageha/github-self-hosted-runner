# github-self-hosted-runner

GitHub Actions の self-hosted runner を、job ごとに使い捨てる環境で動かします。job が終わると実行環境ごと消すので、前の job のファイルや認証情報が次の job に残りません。runner は GitHub App で JIT (1 回限り) の登録を取り、job を 1 件だけ受けます。

| ディレクトリ                  | host                         | job の実行環境                                                                                                                   |
| ----------------------------- | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| [`macos/`](macos/README.md)   | Apple silicon の Mac         | [tart](https://tart.run/) の macOS の VM                                                                                         |
| [`ubuntu/`](ubuntu/README.md) | Proxmox VE 上の Ubuntu の VM | [sysbox](https://github.com/nestybox/sysbox) のコンテナ (job ごとに専用の dockerd を持つ)                                        |
| `common/`                     | 両方                         | 設定の読み込み、GitHub App での runner の登録・削除、最新の runner の tarball の検索。各 host には OS のディレクトリと並べて配る |

セットアップは、下の GitHub App と runner group を用意してから各ディレクトリの README に従います。runner は起動するとすぐ job を受けるので、runner group で使えるリポジトリを先に絞ります。

## GitHub App

runner は organization に登録します。個人アカウントのリポジトリには使えません。

organization に GitHub App を作ります (Settings → Developer settings → GitHub Apps → New GitHub App)。macOS と Ubuntu の host で同じ App を使えます。private key を持つ host は App に付けたすべての権限の token を作れるので、権限は runner の登録に要るものだけにします。

| 項目                                    | 値                                  |
| --------------------------------------- | ----------------------------------- |
| Webhook                                 | Active を外す                       |
| Organization permissions                | Self-hosted runners: Read and write |
| Repository permissions                  | なし                                |
| Where can this GitHub App be installed? | Only on this account                |

作ったら App ID を控え、private key を作って、organization に install します。private key と App ID は、各 host の `~/.config/gha-runner/` に置きます (各 README のセットアップ)。

## runner group

organization の runner group の設定 (Settings → Actions → Runner groups) で、runner を使えるリポジトリを決めます。public リポジトリでは、誰でも出せる PR の workflow が host で動くので、許可しないことを勧めます。

## 開発

[mise](https://mise.jdx.dev/) を入れて、リポジトリのルートで次を実行します。commit 時の検査に使うツールと、検査を実行する git hook ([prek](https://prek.j178.dev/)) が入ります。

```sh
mise trust && mise install
```

| hook                      | 内容                                                                                                       |
| ------------------------- | ---------------------------------------------------------------------------------------------------------- |
| prek に組み込みの hook    | 行末の空白・末尾の改行・YAML / JSON / TOML の構文・shebang 等。main を checkout したままの commit を止める |
| mise-task-docs            | 下のタスク一覧を `mise.toml` から生成する                                                                  |
| dprint                    | JSON / YAML / Markdown / TOML / Dockerfile の整形                                                          |
| jactionlint               | workflow の誤り                                                                                            |
| shellcheck                | `common/`・`macos/`・`ubuntu/` の script と `config.example`                                               |
| hadolint                  | `ubuntu/Dockerfile`                                                                                        |
| typos                     | 英単語の typo                                                                                              |
| zizmor                    | workflow と `.pre-commit-config.yaml` のセキュリティ監査                                                   |
| gitleaks                  | staged の差分の secret                                                                                     |
| commitlint (`commit-msg`) | commit message が [Conventional Commits](https://www.conventionalcommits.org/) か                          |

commit せずに全ファイルを検査するには `mise run pre-commit` を実行します (commit message と `no-commit-to-branch` を除く)。CI は PR ごとに同じ検査を実行します。加えて、参照する action の commit を GitHub の API で確かめ (zizmor と jactionlint の online の検査)、gitleaks で全履歴の secret を検出し (commit 時の gitleaks は staged の差分しか見ないため)、squash merge の commit title になる PR の題を commitlint で検査します。

ツールの版は `mise.toml` で固定し、手元と CI で揃えます。commitlint と、それを動かす Node.js の版だけは `.pre-commit-config.yaml` で固定し、最初に使うときに prek が入れます。版の更新は、Renovate が [msageha/.github の preset](https://github.com/msageha/.github/blob/main/renovate-preset.json) で行います。`ubuntu/Dockerfile` の base image は CI が build を試さないので、動くかを確かめてから手で上げます。

### Claude Code

`@claude` のメンションに応答する workflow (`claude.yaml`) と、毎週月曜 9 時 (JST) に前回からの差分をレビューして指摘を issue にする workflow (`claude-sweep.yaml`) は、リポジトリの secret `CLAUDE_CODE_OAUTH_TOKEN` を使います。`@claude` への応答には、Claude の GitHub App をこのリポジトリに入れることも要ります。応答するのはリポジトリの所有者のメンションだけで、fork からの PR では動きません。

```sh
claude setup-token
gh secret set CLAUDE_CODE_OAUTH_TOKEN --repo msageha/github-self-hosted-runner
```

`claude setup-token` の token は発行から 1 年で失効するので、失効する前に発行し直して secret を更新します。

## ライセンス

Copyright (C) 2026 Mizuki Sango (msageha)

[AGPL-3.0-only](LICENSE) で公開しています。配布するときは、著作権表示を残し、受け取る人にソースコードを同じライセンスで提供する必要があります。改変版をネットワーク越しに使わせるときも、使う人にソースコードを同じように提供する必要があります。

## タスク

`mise run <task>` で実行します。一覧は `mise.toml` の `[tasks]` から hook が生成します。

<!-- dprint-ignore-start -->
<!-- mise-tasks -->
## `docs`

- **Usage:** `docs`

README.md のタスク一覧を mise.toml から生成し直す

## `pre-commit`

- **Usage:** `pre-commit`

全ファイルに pre-commit の hook を実行する (CI の prek job のうち online の検査を除く部分)
<!-- /mise-tasks -->
<!-- dprint-ignore-end -->
