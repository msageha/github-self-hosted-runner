# github-self-hosted-runner

Apple silicon の Mac 1 台で、GitHub Actions の macOS の self-hosted runner を 2 つ動かします。job ごとに [tart](https://tart.run/) の VM を作り、job が終わったら VM ごと消すので、前の job のファイルや認証情報が次の job に残りません。

```mermaid
flowchart LR
    launchd["launchd<br/>(slot 1・slot 2)"] --> slot[gha-runner-slot.sh]
    slot -- tart clone --> vm["VM<br/>(golden image の複製)"]
    slot -- JIT config --> gh[GitHub]
    vm -- job を 1 件実行 --> gh
    slot -- job の後に削除 --> vm
    build[build-golden.sh] -- ツールと gem を焼き込む --> golden[golden image]
    golden --> slot
```

- **slot:** launchd の LaunchAgent が `gha-runner-slot.sh` を繰り返し起動します。1 回の起動で、golden image の複製から VM を作り、GitHub App で JIT (1 回限り) の runner を登録し、job を 1 件実行して VM を消します。
- **golden image:** [cirruslabs の macOS image](https://github.com/cirruslabs/macos-image-templates) に、runner agent と、対象のリポジトリの mise のツールと gem を焼き込んだ VM です。job は毎回ここから始まるので、ツールのダウンロードを待ちません。
- **network:** VM は [softnet](https://github.com/openai/softnet) で動き、internet には出られますが、LAN と host には届きません。

## 前提

| 項目 | 内容 |
| --- | --- |
| host | Apple silicon の Mac。macOS 26 以降 (softnet の要件) |
| macOS の image | host の macOS より新しい macOS の image は動かない |
| VM の数 | Virtualization.framework の上限で、macOS の VM は同時に 2 台まで。slot は 2 つで、golden image を作り直す間は slot 2 を止めて枠を空ける |
| GitHub | runner は organization に登録する。個人アカウントのリポジトリには使えない |

## セットアップ

host で行います。

1. tart と softnet を入れます。softnet は tart の依存で、tap の formula を個別に信頼してから入れます。

   ```sh
   brew trust --formula openai/tools/softnet
   brew install openai/tools/tart
   ```

2. softnet が vmnet の interface を作れるよう、root で動かす許可を与えます。softnet は初期化の後に自分で権限を落とします。Homebrew の softnet はユーザーが書き換えられるので、そこにパスワード無しの sudo を許すと、ユーザーの権限で動くものが root を取れます。root の持ち物の `/usr/local/sbin/softnet` に複製し、その場所にだけ sudo を許します。runner の script は、`/usr/local/sbin` を PATH の先頭に置いて tart にこちらを使わせます。

   ```sh
   sudo install -d -o root -g wheel -m 755 /usr/local/sbin
   sudo install -o root -g wheel -m 755 "$(brew --prefix)/bin/softnet" /usr/local/sbin/softnet
   echo "$USER ALL=(root) NOPASSWD: /usr/local/sbin/softnet" | sudo tee /etc/sudoers.d/softnet >/dev/null
   sudo chmod 440 /etc/sudoers.d/softnet
   sudo visudo -cf /etc/sudoers.d/softnet
   ```

   `brew upgrade` で softnet が更新されたら、2 行目の `install` を実行し直します。

3. host を無人で動かし続ける設定にします。

   | 設定 | 理由 |
   | --- | --- |
   | 自動ログイン (システム設定 → ユーザとグループ) | Virtualization.framework は VM の起動に、ロックの解除された login keychain を要する ([tart FAQ](https://tart.run/faq/))。停電などで再起動しても、LaunchAgent が GUI session で動き出す |
   | `sudo pmset -a sleep 0 disksleep 0 standby 0 powernap 0 hibernatemode 0` | job の途中で眠らない |
   | macOS の自動アップデートを切る (システム設定 → ソフトウェアアップデート) | job の途中で再起動しない。tart の動作も OS の版で変わる |
   | `sudo mdutil -a -i off` (任意) | Spotlight が VM のディスクを索引して VM と I/O を取り合わない |
   | 充電上限 (MacBook のとき、システム設定 → バッテリー) | 常に AC につないだままのバッテリーの劣化を抑える |

   自動ログインには FileVault を切る必要があります。そのぶん、本体を盗まれるとディスクを読まれます。

4. organization に GitHub App を作ります (Settings → Developer settings → GitHub Apps → New GitHub App)。

   | 項目 | 値 |
   | --- | --- |
   | Webhook | Active を外す |
   | Organization permissions | Self-hosted runners: Read and write |
   | Repository permissions | Contents: Read-only (`build-golden.sh` が対象のリポジトリの設定を読む) |
   | Where can this GitHub App be installed? | Only on this account |

   作ったら App ID を控え、private key を作って、organization に install します。

5. 設定と鍵を `~/.config/gha-runner/` に置きます。

   ```sh
   mkdir -m 700 -p ~/.config/gha-runner
   cp <ダウンロードした private key>.pem ~/.config/gha-runner/app.pem
   echo <App ID> > ~/.config/gha-runner/app-id
   chmod 600 ~/.config/gha-runner/app.pem ~/.config/gha-runner/app-id
   ssh-keygen -q -t ed25519 -N "" -C gha-runner-vm -f ~/.config/gha-runner/vm_ed25519
   cp runner/config.example ~/.config/gha-runner/config   # 値を書き換える
   ```

   `GHA_BASE_IMAGE` は host の macOS と同じか古い macOS の image にします。`config.example` の image は macOS 27 なので、macOS 26 の host では書き換えます。

   `vm_ed25519` は host から VM に ssh するための鍵で、`build-golden.sh` が golden image に公開鍵を入れます。

6. `runner/` の中身を host の置き場所 (例: `~/gha-runner`) に置き、golden image を作ってから slot を登録します。初回の golden image の作成は、image の pull (Xcode 入りで 80GB 近い) を含めて 1 時間以上かかります。

   ```sh
   rsync -a runner/ ~/gha-runner/
   ~/gha-runner/build-golden.sh
   ~/gha-runner/install-launch-agents.sh
   ```

workflow では `runs-on` に、config の `GHA_RUNNER_LABELS` の部分集合 (例: `[self-hosted, macOS, ARM64]`) を書きます。organization の runner group の設定 (Settings → Actions → Runner groups) で、使えるリポジトリを決めます。public リポジトリでは、誰でも出せる PR の workflow がこの host で動くので、許可しないことを勧めます。

### TCC (~/Desktop などに置くとき)

`~/Desktop`・`~/Documents`・`~/Downloads` は TCC で保護されていて、launchd から起動した `/bin/bash` は中の script を読めません (`Operation not permitted`)。`/bin/bash` は OS 付属のバイナリなので、許可を求める確認も出ません。これらの場所に置くときは、Homebrew の bash を使います。

1. `brew install bash` で入れ、`brew pin bash` で版を固定します。許可は bash の実パス (Cellar の版を含む) に付くので、更新すると外れて slot が起動できなくなります。
2. config の `GHA_LAUNCHD_BASH` を `/opt/homebrew/bin/bash` にして、`install-launch-agents.sh` を実行します。
3. host の画面に「デスクトップフォルダへのアクセス」の確認が出たら許可します。許可されたかは、slot のログに `Operation not permitted` が出ないことで確かめます。

bash を更新するときは、unpin して更新し、許可し直します。

## 運用

### golden image を作り直す

対象のリポジトリで mise のツールや gem の版が変わると、golden image に無い版を job が毎回ダウンロードするので遅くなります。そのときは `build-golden.sh` を実行します。

- 対象は、App を install したリポジトリのうち、`.github/workflows/` のどれかに `self-hosted` と `macOS` の両方の語を含むリポジトリです (`runs-on` の書き方によらず拾うため、語で判定します)。default branch にある `mise.toml`・`.mise.toml`・`mise.lock`・`.tool-versions`・`Gemfile`・`Gemfile.lock` を一時ディレクトリに取り、終了時に消します。
- 作り直しの間、slot 2 は今の job を終えると止まり、終わると再開します。slot 1 は止まりません。job の無い slot 2 の runner は登録を消して止めます。登録の一覧を取ってから消すまでの数秒の間に job が割り当てられると、その job は runner を失って失敗します。
- 取った設定に従って、golden image の中で `mise install` (postinstall の hook を含む) と `bundle install` を実行します。golden image はすべての job が共有するので、対象のリポジトリに書き込める人は、ほかのリポジトリの job が動く環境を変えられます。対象のリポジトリの書き込み権限を、runner を使う全リポジトリと同じ範囲の信頼できる人に限ります。
- 同時に 2 つは実行できません。強制終了すると `~/Library/Caches/gha-runner/build-golden.lock` が残るので、ほかに実行中でないことを確かめてから消します。
- 引数で image を変えられます (例: `build-golden.sh ghcr.io/cirruslabs/macos-golden-gate-xcode:27.3`)。config の `GHA_BASE_IMAGE` も揃えます。

### script を更新する

実行中の bash は script を少しずつ読むので、上書きすると実行中の slot が壊れます。`rsync` は一時ファイルに書いてから置き換えるので、そのまま使えます。

```sh
rsync -a runner/ ~/gha-runner/
```

`install-launch-agents.sh` は実行中の job も止めるので、slot が job を実行していないときに使います。

### 止める

```sh
launchctl bootout "gui/$(id -u)/local.gha-runner.1"
launchctl bootout "gui/$(id -u)/local.gha-runner.2"
```

### ログ

| ファイル | 内容 |
| --- | --- |
| `~/Library/Logs/gha-runner-<slot>.log` | slot の起動・runner の登録・job の実行 |
| `~/Library/Logs/gha-runner-<slot>.tart.log` | VM (tart run) の出力 |

### 性能とディスク

- 2 つの slot が同時に重い build をすると、CPU を取り合って 1 job あたり 2〜3 倍遅くなります。tart の vCPU はコアの種類 (高性能・高効率) に固定できません。
- host が VM のために使うディスクは、golden image との差分 (job が書いた分) だけで、job が終われば戻ります。空きが 30GB を切ると、slot は新しい job を受けません。

## 開発

commit 時の検査は [prek](https://prek.j178.dev/) で動かします。hook のツールは `.pre-commit-config.yaml` の各 repo の `rev` で版を固定し、prek が隔離環境に入れます。

```sh
brew install prek
prek install
```

| hook | 内容 |
| --- | --- |
| pre-commit-hooks | 行末の空白・末尾の改行・YAML / JSON / TOML の構文・shebang 等。main を checkout したままの commit を止める |
| shellcheck | `runner/` の script と `config.example` |
| typos | 英単語の typo |
| zizmor | workflow のセキュリティ監査 |
| gitleaks | staged の差分の secret |
| commitlint (`commit-msg`) | commit message が [Conventional Commits](https://www.conventionalcommits.org/) か |

CI (`.github/workflows/ci.yaml`) は、PR ごとに commit message と `no-commit-to-branch` を除く hook を全ファイルに実行し、gitleaks で全履歴の secret を検出します (commit 時の gitleaks は staged の差分しか見ないため)。
