# job を実行するコンテナの image。sysbox で動かし、コンテナごとに専用の dockerd を持つ。
# build-image.sh が runner の tarball の URL と sha256 を渡して build する
# mise や setup-* が落とす配布済みのバイナリは、GitHub-hosted の ubuntu-latest (24.04) の共有ライブラリを前提に build されている。
# 26.04 には libxml2.so.2 (swiftlint が使う) が無いなど、新しい版の base image では動かないものがある
FROM ubuntu:24.04

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG RUNNER_URL
ARG RUNNER_SHA256

# job がよく前提にするツールと、配布済みのバイナリが読み込む共有ライブラリ (libxml2: swiftlint)。
# 言語のツールは job が setup-* や mise で入れる
RUN apt-get update \
	&& apt-get install -y --no-install-recommends \
		build-essential ca-certificates curl git git-lfs gnupg jq libxml2 python3 sudo unzip xz-utils zip \
	&& install -m 0755 -d /etc/apt/keyrings \
	&& curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
	&& . /etc/os-release \
	&& echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" \
		>/etc/apt/sources.list.d/docker.list \
	&& apt-get update \
	&& apt-get install -y --no-install-recommends \
		containerd.io docker-buildx-plugin docker-ce docker-ce-cli docker-compose-plugin \
	&& rm -rf /var/lib/apt/lists/*

# GitHub-hosted runner と同じく、job は sudo のできる runner ユーザーで動く。
# root にしても sysbox のコンテナの root は host では権限の無いユーザーだが、runner は root での実行を拒む
RUN useradd -m -s /bin/bash runner \
	&& usermod -aG docker runner \
	&& echo 'runner ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/runner \
	&& chmod 440 /etc/sudoers.d/runner

WORKDIR /home/runner/actions-runner
RUN curl -fsSL -o /tmp/actions-runner.tar.gz "$RUNNER_URL" \
	&& echo "$RUNNER_SHA256  /tmp/actions-runner.tar.gz" | sha256sum -c - \
	&& tar -xzf /tmp/actions-runner.tar.gz \
	&& rm /tmp/actions-runner.tar.gz \
	&& ./bin/installdependencies.sh \
	&& rm -rf /var/lib/apt/lists/* \
	&& chown -R runner:runner /home/runner

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
USER runner
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
