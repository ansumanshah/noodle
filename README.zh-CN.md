<p align="center">
  <img src="website/public/brand/icon/noodle-app-icon-256.png" width="96" height="96" alt="Noodle 应用图标">
</p>
<h1 align="center">Noodle</h1>

<p align="center">
一个原生 Mac 应用，管理兼容 Docker 的容器、本地模型、只读数据库连接和 GitHub Actions Runner。
</p>

<p align="center">
  <a href="https://github.com/ansumanshah/noodle/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/ansumanshah/noodle/ci.yml?branch=main&label=CI&style=flat-square"></a>
  <a href="https://github.com/ansumanshah/noodle/releases"><img alt="Release" src="https://img.shields.io/github/v/release/ansumanshah/noodle?include_prereleases&label=release&style=flat-square"></a>
  <a href="LICENSE"><img alt="License: Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-blue?style=flat-square"></a>
  <img alt="macOS 26 or later on Apple silicon" src="https://img.shields.io/badge/macOS%2026%2B-Apple%20silicon-111111?style=flat-square&logo=apple">
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="https://getnoodle.dev/docs/">文档</a> · <a href="docs/architecture/overview.md">架构</a> · <a href="https://github.com/ansumanshah/noodle/releases">下载发行版</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/public/media/containers-dark.webp">
  <img alt="Noodle 中运行的示例 Compose 项目和容器" src="website/public/media/containers-light.webp" width="100%">
</picture>

## 开始使用

需要 Apple 芯片和 macOS 26 或更高版本。Noodle 目前处于 Beta 阶段。

[下载磁盘映像](https://github.com/ansumanshah/noodle/releases/latest)，将 Noodle 拖到“应用程序”文件夹后再打开。选择“容器”即可试用，无需下载模型。也可以用 Homebrew 安装。

```sh
brew install --cask ansumanshah/tap/noodle
```

若 Homebrew 要求信任第三方 tap，请先查看 [tap 源码](https://github.com/ansumanshah/homebrew-tap)，确认后运行 `brew trust ansumanshah/tap`，再重新安装。

## 用自己的项目试一试

已经在用其他 Docker 引擎？让项目在原引擎上继续运行，在其 Compose 文件所在的文件夹中执行：

```sh
noodle setup --no-use
noodle try
```

Noodle 会启动一份项目副本，使用独立名称、空闲端口和空数据卷，与当前引擎逐个比较服务的状态，结束后删除副本。您的容器、数据卷和文件不会改变。如果服务会发送邮件或调用其他系统，副本中同样会执行。

## 运行第一个容器

在应用中完成设置后，请打开新的终端窗口。以下命令保留当前 Docker 上下文，在本机分配一个空闲端口并启动 Redis。若已有名为 `noodle-demo` 的容器，请将下文中的名称全部换成一个新名称。

```sh
noodle setup --no-use
noodle container run redis:8-alpine --name noodle-demo --port 6379
noodle container exec noodle-demo -- redis-cli PING
```

看到 `PONG` 即表示 Redis 已就绪。在“容器”中查看端口和日志。试用完成后，运行 `noodle container rm noodle-demo --yes` 删除刚创建的容器。详见[安装说明](https://getnoodle.dev/docs/install/)。

Noodle 适合在同一台 Mac 上运行服务并查看数据。修改数据或表结构时，请使用其他数据库编辑器。使用 Intel 芯片的 Mac 可以选择 [Docker Desktop 的 Intel 版本](https://docs.docker.com/desktop/setup/install/mac-install/)。

## 核心功能

- **容器。** 通过本地 Unix 套接字使用 `docker`、Compose 和 Buildx。容器在 Linux 虚拟机中运行，虚拟机空闲时自动休眠。支持通过 Rosetta 运行 amd64 镜像、Linux 虚拟机和单节点 Kubernetes。
- **模型。** 运行本地 MLX 和 GGUF 模型，提供兼容 OpenAI 和 Anthropic 的 API。大部分模型使用 mlx-serve，部分 GGUF 模型使用独立的 llama.cpp 运行时。参见[本地模型](docs/architecture/models.md)。
- **任务。** 在一次性容器中对文件夹副本运行 Claude Code 或 Codex。任务结束后，可以先审查补丁，再应用更改。云端任务使用你的 API 密钥。
- **数据库。** 浏览表格、运行只读 SQL，或从 DataGrip 和 DBeaver 导入连接信息，无需 AI 服务。可选的 Claude 问答会将问题、表结构和部分示例值发送至 Anthropic。[了解发送内容](https://getnoodle.dev/docs/models/data/#what-claude-is-told)。
- **Runner。** 在 Linux 容器或 macOS 中运行一次性 GitHub Actions Runner。Linux 任务可访问 Docker 套接字。为仓库启用的 macOS 任务默认以当前 Mac 用户身份运行，也可选择实验性的临时虚拟机模式。
- **开发环境。** 使用 `devcontainer.json` 启动开发容器，为各个 Git worktree 隔离 Compose 项目，或使用支持快照和暂停的 macOS 虚拟机。虚拟机桌面和其他 MCP 工具见[架构概览](docs/architecture/overview.md#0028-mcp-server)。

启动、构建和空闲状态的实测数据见[性能基准](https://getnoodle.dev/docs/benchmarks/)和[基准测试工具](bench/README.md)。

## 开源协议

Apache-2.0。详见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)。
