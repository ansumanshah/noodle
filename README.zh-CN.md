<p align="center">
  <img src="website/public/brand/icon/noodle-app-icon-256.png" width="128" height="128" alt="Noodle 应用图标">
</p>
<h1 align="center">Noodle</h1>

<p align="center">
面向 Apple 芯片 Mac 的 Docker 兼容容器引擎，原生 macOS 应用可管理容器、本地模型、数据库和 GitHub Actions Runner。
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

<img alt="Noodle 窗口展示 Compose 项目和容器" src="website/public/media/containers-dark.webp">

```sh
brew install --cask ansumanshah/tap/noodle
noodle setup
docker --context noodle run --rm alpine echo hello
noodle model run qwen3.5-4b
```

需要配备 Apple 芯片并运行 macOS 26 或更高版本的 Mac。Noodle 目前处于 Beta 阶段。也可以从 [GitHub Releases](https://github.com/ansumanshah/noodle/releases) 下载磁盘映像。若 Homebrew 提示信任第三方 tap，请先运行 `brew trust ansumanshah/tap`。

## 核心功能

- **容器。** 通过本地 Unix 套接字使用 `docker`、Compose 和 Buildx。容器在 Linux 虚拟机中运行，虚拟机空闲时自动休眠。支持通过 Rosetta 运行 amd64 镜像、Linux 虚拟机和单节点 Kubernetes。
- **模型。** 运行本地 MLX 和 GGUF 模型，提供兼容 OpenAI 和 Anthropic 的 API。大部分模型使用 mlx-serve，部分 GGUF 模型使用独立的 llama.cpp 运行时。参见[本地模型](docs/architecture/models.md)。
- **任务。** 在一次性容器中对文件夹副本运行 Claude Code 或 Codex。任务结束后，可以先审查补丁，再应用更改。云端任务使用你的 API 密钥。
- **数据库。** 在应用中浏览受支持的数据库，可选用 Claude 帮助规划只读查询。命令行和显式启用的 MCP 工具可读取 Noodle 容器中运行的受支持数据库。
- **Runner。** 在 Linux 容器或 macOS 中运行一次性 GitHub Actions Runner。Linux 任务可访问 Docker 套接字。为仓库启用的 macOS 任务默认以当前 Mac 用户身份运行，也可选择实验性的临时虚拟机模式。
- **开发环境。** 使用 `devcontainer.json` 启动开发容器，为各个 Git worktree 隔离 Compose 项目，或使用支持快照和暂停的 macOS 虚拟机。虚拟机桌面和其他 MCP 工具见[架构概览](docs/architecture/overview.md#0028-mcp-server)。

启动、构建和空闲状态的实测数据见[性能基准](https://getnoodle.dev/docs/benchmarks/)和[基准测试工具](bench/README.md)。

## 开源协议

Apache-2.0。详见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)。
