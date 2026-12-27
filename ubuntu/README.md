# Ubuntu の runner

Proxmox VE 上の Ubuntu の VM 1 台で、GitHub Actions の Linux の self-hosted runner を複数動かします。job ごとに [sysbox](https://github.com/nestybox/sysbox) のコンテナを作り、job が終わったらコンテナごと消すので、前の job のファイルや認証情報が次の job に残りません。

```mermaid
flowchart LR
    systemd["systemd --user<br/>(gha-runner@1・@2 …)"] --> slot[gha-runner-slot.sh]
    slot -- JIT の runner を登録 --> gh[GitHub]
    slot -->|"docker run --runtime=sysbox-runc<br/>(JIT config を stdin で渡す)"| ctr["コンテナ<br/>(runner + 専用の dockerd)"]
    ctr -- job を 1 件実行 --> gh
    slot -- job の後に削除 --> ctr
    build[build-image.sh] -- runner を焼き込む --> image[gha-runner image]
    image --> slot
```

- **slot:** user の systemd の timer が `gha-runner-slot.sh` を、終わるたびに起動し直します。1 回の起動で、GitHub App で JIT の runner を登録し、コンテナで job を 1 件実行してコンテナを消します。
- **コンテナ:** sysbox で動くので、`--privileged` も VM の `docker.sock` の mount も無しに、コンテナの中で専用の dockerd を動かせます。job の `docker build`・`services:`・`container:` はその dockerd で動き、作った image・volume・コンテナはコンテナと一緒に消えます。コンテナの root は VM では権限の無い uid に対応付けられます。
- **network:** slot ごとに別の Docker network (bridge) につなぐので、job のコンテナどうしは L2 でもつながりません。Proxmox firewall で VM から LAN 宛を落とすので、internet には出られますが LAN には届きません。

## 前提

| 項目      | 内容                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| network   | VM を置く bridge から internet に出られること。専用の VLAN (VLAN aware の bridge と、上流の switch・router の設定が要る) に置くと、LAN の機器と L2 でも分かれる                                                                                                                                                                                                                                                                                         |
| VM の OS  | Ubuntu 26.04。sysbox の対応表にはまだ無い版で、AppArmor の設定を 1 つ足して使う (手順 3)                                                                                                                                                                                                                                                                                                                                                                |
| CPU       | x86_64 (Proxmox VE の要件)。label は config の `GHA_RUNNER_LABELS` で合わせる                                                                                                                                                                                                                                                                                                                                                                           |
| slot の数 | 同時に動かす job の数。job ごとの上限 (`GHA_JOB_CPU`・`GHA_JOB_MEMORY_MB`) の合計は VM を超えてよい。重い job が重なって VM のメモリが尽きると、kernel は最も多くメモリを使うプロセス (ふつうは job のもの) を kill する。dockerd と sysbox は `oom_score_adj` が低く選ばれにくい。job ごとのプロセス・thread の数の上限 (8192) に slot の数を掛けても、VM 自身の分を残して VM の `kernel.threads-max` (`sysctl kernel.threads-max`) を下回るようにする |

## セットアップ

### 1. VM を作る (Proxmox host)

Proxmox host の shell で、Ubuntu の cloud image から VM を作ります。`<…>` は環境に合わせます。IP は static にし、DNS は LAN の外の resolver にします。下の firewall は LAN 宛をすべて落とすので、LAN の DHCP server と DNS server には届かないためです。メモリは、config の既定の上限 (1 job 4GB) まで使う job が 2 つ重なっても足りる分に、VM 自身の分 (2GB 程度) を足しています。

```sh
img_dir=$(mktemp -d) && cd "$img_dir" &&
  wget https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img https://cloud-images.ubuntu.com/resolute/current/SHA256SUMS &&
  sha256sum -c --ignore-missing SHA256SUMS
```

`sha256sum -c` が `OK` を出したときだけ、同じ shell で VM を作ります。出さなければ取り直します。

```sh
qm create <vmid> --name gha-runner --ostype l26 --cpu host --cores 8 --memory 10240 \
  --net0 virtio,bridge=<bridge>,firewall=1 --scsihw virtio-scsi-single \
  --serial0 socket --vga serial0
qm set <vmid> --scsi0 <storage>:0,import-from=$img_dir/resolute-server-cloudimg-amd64.img,discard=on,ssd=1
qm disk resize <vmid> scsi0 100G
qm set <vmid> --ide2 <storage>:cloudinit --boot order=scsi0 \
  --ciuser <user> --sshkeys <管理端末の ssh 公開鍵のファイル> \
  --ipconfig0 ip=<VM の IP>/<prefix>,gw=<gateway> --nameserver "1.1.1.1 1.0.0.1"
```

VM を作ったら `rm -r "$img_dir"` で image を消します。専用の VLAN に置くときは、`net0` に `tag=<VLAN ID>` を足します。`net0` の `firewall=1` が、この NIC に次の firewall をかけます。VM はまだ起動しません。

### 2. LAN 宛を落とす (Proxmox host)

`/etc/pve/firewall/<vmid>.fw` に書きます。ルールは上から順に評価されます。確立済みの接続の応答 (管理端末からの ssh への返信) はルールより先に通るので、OUT のルールに落とされません。`dhcp`・`ndp` は、省略するとそれぞれの通信がルールより先に許されるので、使わない (IP は static で IPv6 は使わない) ことを明示します。

```ini
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT
dhcp: 0
ndp: 0

[RULES]
IN SSH(ACCEPT) -source <管理端末の IP>
OUT DROP -dest 10.0.0.0/8
OUT DROP -dest 172.16.0.0/12
OUT DROP -dest 192.168.0.0/16
OUT DROP -dest 100.64.0.0/10
OUT DROP -dest 169.254.0.0/16
OUT DROP -dest 224.0.0.0/4
OUT DROP -dest 255.255.255.255
OUT DROP -dest ::/0
```

- `100.64.0.0/10` は Tailscale などの CGNAT の帯域、`169.254.0.0/16` は link-local です。`224.0.0.0/4` (multicast) と `255.255.255.255` (broadcast) は、同じ L2 の LAN の機器に届く mDNS・SSDP などを落とします。
- IPv6 は使わないので、外向きをすべて落とします。LAN の機器の link-local や global のアドレスに届かないようにするためです。
- LAN や Proxmox host が上の帯域の外の IPv4 アドレス (global のアドレス) を持ち、VM から経路があるなら、そのアドレスも同じ形で足します。
- router のポート転送で LAN のサービスを公開しているなら、VM は global の IP 宛 (この firewall は落とさない) から NAT reflection で LAN に届きます。router で、VM を NAT reflection の対象から外すか、VM から LAN への転送を拒否します。
- VM の firewall は、datacenter の firewall (Datacenter → Firewall → Options → Firewall) が有効なときだけ効きます。まだ無効なら、有効にすると host 自身にも既定の DROP が効くので、[Proxmox VE Firewall](https://pve.proxmox.com/wiki/Firewall) の management の設定を確かめ、host への ssh を開いたまま有効にします。

firewall を書いてから VM を起動します。

```sh
qm start <vmid>
```

cloud-init が終わったら VM に ssh し、`curl -m 5 http://<LAN の機器の IP>` と `curl -m 5 -k https://<Proxmox host の IP>:8006` が timeout し、`curl -sI https://github.com` が応答することを確かめます。

### 3. Docker と sysbox を入れる (VM)

VM に ssh して入れます。Docker は Docker の apt リポジトリから入れます (sysbox は snap の Docker では動きません)。

```sh
sudo apt-get update
sudo apt-get install -y ca-certificates curl jq openssl rsync
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
sudo usermod -aG docker "$USER"
```

sysbox は [release](https://github.com/nestybox/sysbox/releases) の package を、release に載っている sha256 と照合して入れます (例は v0.7.2 の amd64)。installer が Docker の設定 (`/etc/docker/daemon.json`) に `sysbox-runc` を足して Docker を再起動します。installer は、Docker の network の帯域が `daemon.json` に無ければ、`bip` (docker0) を `172.20.0.1/16`、`default-address-pools` (slot の network) を `172.25.0.0/16` にします。管理端末や VPN の IP がこの帯域にあると、VM からの応答がその帯域の Docker の bridge (docker0 は Docker の再起動の後、slot の network は slot が作った後) に流れて ssh が切れます。installer は default gateway の先にある帯域との重なりを調べないので、LAN の別の segment や VPN の帯域と重なるときは、sysbox を入れる前に、重ならない帯域を書いておきます (installer は既にある値を変えません)。Docker を入れた直後の VM には `daemon.json` が無いので、次のように作ります。

```sh
echo '{"bip": "<docker0 の IP>/<prefix>", "default-address-pools": [{"base": "<帯域>/16", "size": 24}]}' | sudo tee /etc/docker/daemon.json >/dev/null
```

```sh
curl -fsSLO https://github.com/nestybox/sysbox/releases/download/v0.7.2/sysbox-ce_0.7.2.linux_amd64.deb &&
  echo "50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9  sysbox-ce_0.7.2.linux_amd64.deb" | sha256sum -c - &&
  sudo apt-get install -y ./sysbox-ce_0.7.2.linux_amd64.deb
rm sysbox-ce_0.7.2.linux_amd64.deb
```

Ubuntu 26.04 の AppArmor の `fusermount3` の profile は、sysbox-fs が FUSE を mount するのを拒み、sysbox のコンテナが起動しません ([sysbox#947](https://github.com/nestybox/sysbox/issues/947)。v0.7.2 で未修正)。profile の local の追記で、`/var/lib/sysboxfs/` の下への mount だけを許します。sysbox がこの profile に対応したら、この追記は消します。

```sh
printf '%s\n' \
  'mount fstype=@{fuse_types} options=(nosuid,nodev,rw) -> /var/lib/sysboxfs/**/,' \
  'mount fstype=@{fuse_types} options=(nosuid,nodev,ro) -> /var/lib/sysboxfs/**/,' \
  'umount /var/lib/sysboxfs/**/,' | sudo tee /etc/apparmor.d/local/fusermount3 >/dev/null
sudo apparmor_parser -r /etc/apparmor.d/fusermount3
sudo systemctl restart sysbox
```

slot を、ログインしていない間も、VM の再起動の後も動かすため、user の systemd を常駐させます。docker group を反映させるため、最後に再起動します。

```sh
sudo loginctl enable-linger "$USER"
sudo reboot
```

### 4. 設定と鍵を置く

リポジトリの checkout がある管理端末から、`common/` と `ubuntu/` を VM の `~/gha-runner` の下に置き、[GitHub App](../README.md#github-app) の鍵と config を送ります。

```sh
rsync -a common ubuntu <user>@<VM の IP>:gha-runner/
ssh <user>@<VM の IP> 'mkdir -m 700 -p ~/.config/gha-runner'
scp <ダウンロードした private key>.pem <user>@<VM の IP>:.config/gha-runner/app.pem
scp ubuntu/config.example <user>@<VM の IP>:.config/gha-runner/config
```

VM で App ID を置き、config の値を書き換えます。

```sh
echo <App ID> > ~/.config/gha-runner/app-id
chmod 600 ~/.config/gha-runner/app.pem ~/.config/gha-runner/app-id
```

### 5. image を作って slot を動かす (VM)

image を作り、slot を登録します (例は 2 つ)。slot は、job のコンテナをつなぐ Docker network `gha-runner-<slot>` を初回の起動で作ります。

```sh
~/gha-runner/ubuntu/build-image.sh
mkdir -p ~/.config/systemd/user
cp ~/gha-runner/ubuntu/gha-runner@.service ~/gha-runner/ubuntu/gha-runner@.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now gha-runner@1.timer gha-runner@2.timer
```

workflow では `runs-on` に、config の `GHA_RUNNER_LABELS` の部分集合 (例: `[self-hosted, Linux, X64]`) を書きます。使えるリポジトリは [runner group](../README.md#runner-group) で決めます。

## 運用

### image を作り直す

image は runner と package の版を作ったときのまま持ちます。runner は古くなると job の開始時に自分を更新してから動くので遅くなり、package の security fix も入りません。定期的に作り直します。`build-image.sh` は build cache を使わずに作り直します。job を実行中か待っているコンテナは古い image のまま次の job を 1 件実行し、その後の slot の起動から新しい image を使います。

```sh
~/gha-runner/ubuntu/build-image.sh
docker image prune -f
```

### script を更新する

実行中の bash は script を少しずつ読むので、上書きすると実行中の slot が壊れます。`rsync` は一時ファイルに書いてから置き換えるので、管理端末からそのまま使えます。`gha-runner@.service`・`gha-runner@.timer` を変えたときは、`~/.config/systemd/user/` に写して `systemctl --user daemon-reload` します。

```sh
rsync -a common ubuntu <user>@<VM の IP>:gha-runner/
```

### 止める

実行中の job も止まります。

```sh
systemctl --user disable --now gha-runner@1.timer gha-runner@2.timer
systemctl --user stop gha-runner@1 gha-runner@2
```

### ログ

```sh
journalctl --user -u 'gha-runner@*' -f
```

### VM の更新

job が動く境界は VM の kernel です。kernel の更新は再起動で効くので、job の無いときに再起動します。

### 性能とディスク

- job のコンテナの dockerd は毎回空から始まるので、job が使う Docker の image は毎回 pull します。
- 空きが 20GB を切ると、slot は新しい job を受けません。job が書いた分 (`/var/lib/containerd`・`/var/lib/docker`・`/var/lib/sysbox`) は job が終われば戻ります。job ごとのディスクの上限は無いので、1 つの job が VM のディスクを埋めると、同時に動くほかの job も書き込めずに失敗します。

## 隔離の範囲

- job どうし: job ごとにコンテナと dockerd を作って消すので、前の job が残したファイル・プロセス・image は次の job から見えません。同時に動く job は別の bridge につながるので、互いに通信できません。
- job から VM: job のコンテナは VM と kernel を共有します。sysbox は user namespace でコンテナの root を VM の権限の無い uid に対応付けますが、kernel の脆弱性を突かれると VM の root に届き、その VM で後から動く job に手が届きます。VM を job ごとに作り直す方式より境界は弱く、VM を定期的に snapshot へ戻すには Proxmox host での操作が要ります。job のコンテナから VM 自身の IP (bridge の gateway と LAN 側のアドレス) には届くので、VM で待ち受けるのは鍵認証の sshd だけにします。
- VM から外: Proxmox firewall で LAN 宛の IP の通信を落とすので、VM の root を取られても LAN のサービスには届きません。internet には出られます。VM を LAN と同じ bridge に置くと L2 は共有したままなので、VM の root を取られると、ARP のなりすましなどで同じ L2 の機器の通信を妨げられます。専用の VLAN に置くとこれも防げます。
