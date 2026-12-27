# macOS の runner

Apple silicon の Mac 1 台で、GitHub Actions の macOS の self-hosted runner を 2 つ動かします。job ごとに [tart](https://tart.run/) の VM を作り、job が終わったら VM ごと消すので、前の job のファイルや認証情報が次の job に残りません。

```mermaid
flowchart LR
    launchd["launchd<br/>(slot 1・slot 2)"] --> slot[gha-runner-slot.sh]
    slot -- tart clone --> vm["VM<br/>(golden image の複製)"]
    slot -- runner を展開し JIT config を渡す --> vm
    slot -- JIT の runner を登録 --> gh[GitHub]
    vm -- job を 1 件実行 --> gh
    slot -- job の後に削除 --> vm
    build[build-golden.sh] -- macOS の image を複製 --> golden[golden image]
    build -- 最新を取得 --> tarball[runner の tarball]
    golden --> slot
    tarball --> slot
```

- **slot:** launchd の LaunchAgent が `gha-runner-slot.sh` を繰り返し起動します。1 回の起動で、golden image の複製から VM を作り、host にある runner の tarball を VM に展開し、GitHub App で JIT (1 回限り) の runner を登録し、job を 1 件実行して VM を消します。ssh の公開鍵は、image に入っている [Tart Guest Agent](https://github.com/cirruslabs/tart-guest-agent) を通す `tart exec` で VM に入れ、runner の展開と job の実行は ssh で行います。
- **golden image:** [cirruslabs の macOS image](https://github.com/cirruslabs/macos-image-templates) を複製しただけの、起動しない VM です。job は毎回ここから始まります。job が使うツールは、各リポジトリの workflow が job の中で入れます。
- **network:** VM は [softnet](https://github.com/openai/softnet) で動き、internet には出られますが、private の address (LAN 等) には届きません。host には、VM の default gateway (host の vmnet の address) 宛なら届きます。host ですべての interface を待ち受けるサービス (リモートログインの sshd 等) には job から接続できるので、host のサービスは localhost だけで待ち受けるか、認証を鍵に限ります。router のポート転送で LAN のサービスを公開していて、router の NAT reflection が有効なら、VM から global の IP 宛に送った通信は softnet では落ちず、LAN のサービスに届きます。VM の通信は host の IP から出るので、router で NAT reflection を切るか、送信元が host の通信を NAT reflection の対象から外します。どちらでも、host 自身も global の IP 宛では LAN のサービスに届かなくなります。

## 前提

| 項目           | 内容                                                                           |
| -------------- | ------------------------------------------------------------------------------ |
| host           | Apple silicon の Mac。macOS 26 以降 (softnet の要件)                           |
| macOS の image | host の macOS より新しい macOS の image は動かない                             |
| VM の数        | Virtualization.framework の上限で、macOS の VM は同時に 2 台まで。slot は 2 つ |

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

   | 設定                                                                     | 理由                                                                                                                                                                                   |
   | ------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
   | 自動ログイン (システム設定 → ユーザとグループ)                           | Virtualization.framework は VM の起動に、ロックの解除された login keychain を要する ([tart FAQ](https://tart.run/faq/))。停電などで再起動しても、LaunchAgent が GUI session で動き出す |
   | `sudo pmset -a sleep 0 disksleep 0 standby 0 powernap 0 hibernatemode 0` | job の途中で眠らない                                                                                                                                                                   |
   | macOS の自動アップデートを切る (システム設定 → ソフトウェアアップデート) | job の途中で再起動しない。tart の動作も OS の版で変わる                                                                                                                                |
   | `sudo mdutil -a -i off` (任意)                                           | Spotlight が VM のディスクを索引して VM と I/O を取り合わない                                                                                                                          |
   | 充電上限 (MacBook のとき、システム設定 → バッテリー)                     | 常に AC につないだままのバッテリーの劣化を抑える                                                                                                                                       |

   自動ログインには FileVault を切る必要があります。そのぶん、本体を盗まれるとディスクを読まれます。

4. [GitHub App](../README.md#github-app) を用意します。

5. 設定と鍵を `~/.config/gha-runner/` に置きます。リポジトリの checkout で実行します。

   ```sh
   mkdir -m 700 -p ~/.config/gha-runner
   cp <ダウンロードした private key>.pem ~/.config/gha-runner/app.pem
   echo <App ID> > ~/.config/gha-runner/app-id
   chmod 600 ~/.config/gha-runner/app.pem ~/.config/gha-runner/app-id
   ssh-keygen -q -t ed25519 -N "" -C gha-runner-vm -f ~/.config/gha-runner/vm_ed25519
   cp macos/config.example ~/.config/gha-runner/config   # 値を書き換える
   ```

   `GHA_BASE_IMAGE` は host の macOS と同じか古い macOS の image にします。`config.example` の image は macOS 27 なので、macOS 26 の host では書き換えます。

   `vm_ed25519` は host から VM に ssh するための鍵で、slot が VM を作るたびに公開鍵を入れます。

6. `common/` と `macos/` を host の同じディレクトリ (例: `~/gha-runner`) の下に置き、golden image と runner の tarball を用意してから slot を登録します。初回は image の pull (Xcode 入りで 80GB 近い) に 1 時間以上かかります。

   ```sh
   rsync -a common macos ~/gha-runner/
   ~/gha-runner/macos/build-golden.sh
   ~/gha-runner/macos/install-launch-agents.sh
   ```

workflow では `runs-on` に、config の `GHA_RUNNER_LABELS` の部分集合 (例: `[self-hosted, macOS, ARM64]`) を書きます。使えるリポジトリは [runner group](../README.md#runner-group) で決めます。

### TCC (~/Desktop などに置くとき)

`~/Desktop`・`~/Documents`・`~/Downloads` は TCC で保護されていて、launchd から起動した `/bin/bash` は中の script を読めません (`Operation not permitted`)。`/bin/bash` は OS 付属のバイナリなので、許可を求める確認も出ません。これらの場所に置くときは、Homebrew の bash を使います。

1. `brew install bash` で入れ、`brew pin bash` で版を固定します。許可は bash の実パス (Cellar の版を含む) に付くので、更新すると外れて slot が起動できなくなります。
2. config の `GHA_LAUNCHD_BASH` を `/opt/homebrew/bin/bash` にして、`install-launch-agents.sh` を実行します。
3. host の画面に「デスクトップフォルダへのアクセス」の確認が出たら許可します。許可されたかは、slot のログに `Operation not permitted` が出ないことで確かめます。

bash を更新するときは、unpin して更新し、許可し直します。

## 運用

### golden image を作り直す

golden image と runner の tarball は、`build-golden.sh` を実行したときの版のまま使います。runner は古くなると job の開始時に自分を更新してから動くので遅くなります。runner の新しい版が出たときと、macOS の image を新しい Xcode のものにするときに、`build-golden.sh` を実行します。job が使うツール (mise・gem・Android SDK 等) は golden image に入れず、各リポジトリの workflow が job の中で入れます。

- VM を起動しないので、slot は止まりません。置き換えた後に slot が作る VM から、新しい golden image と tarball を使います。golden image と tarball は別々に置き換わり、途中で止まっても、それぞれ前のものか新しいもののどちらかが残ります。
- 引数で image を変えられます (例: `build-golden.sh ghcr.io/cirruslabs/macos-golden-gate-xcode:27.3`)。config の `GHA_BASE_IMAGE` も揃えます。image を変えると、host にある image と異なる layer の分 (Xcode を含めて数十 GB) を pull するので、slot が job を受ける下限 (空き 30GB) とは別にその分の空きを用意します。足りないと、pull と実行中の job が disk 不足で失敗します。

### script を更新する

実行中の bash は script を少しずつ読むので、上書きすると実行中の slot が壊れます。`rsync` は一時ファイルに書いてから置き換えるので、そのまま使えます。

```sh
rsync -a common macos ~/gha-runner/
```

`install-launch-agents.sh` は実行中の job も止めるので、slot が job を実行していないときに使います。

### 止める

実行中の job も止まります。次のログインで再び動き出すので、止めたままにするときは `~/Library/LaunchAgents/local.gha-runner.<slot>.plist` も消します。

```sh
launchctl bootout "gui/$(id -u)/local.gha-runner.1"
launchctl bootout "gui/$(id -u)/local.gha-runner.2"
```

### ログ

| ファイル                                    | 内容                                   |
| ------------------------------------------- | -------------------------------------- |
| `~/Library/Logs/gha-runner-<slot>.log`      | slot の起動・runner の登録・job の実行 |
| `~/Library/Logs/gha-runner-<slot>.tart.log` | VM (tart run) の出力                   |

### 性能とディスク

- 2 つの slot が同時に重い build をすると、CPU を取り合って 1 job あたり 2〜3 倍遅くなります。tart の vCPU はコアの種類 (高性能・高効率) に固定できません。
- host が VM のために使うディスクは、golden image との差分 (job が書いた分) だけで、job が終われば戻ります。空きが 30GB を切ると、slot は新しい job を受けません。
