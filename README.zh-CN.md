<p align="center">
  <img src="website/public/brand/icon/noodle-app-icon-256.png" width="128" height="128" alt="Noodle 应用图标">
</p>
<h1 align="center">Noodle</h1>
<h3 align="center">你的 <code>docker</code> 命令和本地模型，跑在 7 MB 的引擎上</h3>

<p align="center">
专为 Apple Silicon 打造的轻量级原生 macOS 应用：集成了兼容 Docker 的容器引擎、本地 AI 模型（MLX / GGUF）和自托管 GitHub Actions Runner。空闲内存约 7 MB，0 空闲唤醒，无需账号，无遥测。
</p>

<p align="center">
  <a href="https://github.com/ansumanshah/noodle/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/ansumanshah/noodle/ci.yml?branch=main&label=CI&style=flat-square"></a>
  <a href="https://github.com/ansumanshah/noodle/releases"><img alt="Release" src="https://img.shields.io/github/v/release/ansumanshah/noodle?include_prereleases&label=release&style=flat-square"></a>
  <a href="LICENSE"><img alt="License: Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-blue?style=flat-square"></a>
  <img alt="macOS 26 or later on Apple silicon" src="https://img.shields.io/badge/macOS%2026%2B-Apple%20silicon-111111?style=flat-square&logo=apple">
  <a href="https://getnoodle.dev/docs/benchmarks/"><img alt="Benchmarks" src="https://img.shields.io/badge/benchmarks-same%20Mac%2C%20raw%20data-8a4fff?style=flat-square"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="https://getnoodle.dev">官网</a> · <a href="https://getnoodle.dev/docs/benchmarks/">性能基准</a> · <a href="https://github.com/ansumanshah/noodle/releases">下载发行版</a>
</p>

<img alt="Noodle 窗口展示 Compose 项目和容器" src="website/public/media/containers-dark.webp">

```sh
brew install --cask ansumanshah/tap/noodle
noodle setup
docker run --rm alpine echo hello
noodle model run qwen3.5-4b
```

支持 Apple Silicon Mac（macOS 26 及以上，Beta 版）。也可以从 [GitHub Releases](https://github.com/ansumanshah/noodle/releases) 下载 `Noodle-26.12.10.dmg`。

## 同机性能对比（Mac mini M4）

<img alt="Noodle、Docker Desktop、OrbStack 和 Kiri 在同一台 Mac mini M4 上的对比" src="website/public/media/compare.webp">

所有引擎均在同一台 Mac mini M4（4 vCPU、2 GiB）上通过同一个 `docker` CLI 测试，取中位数：

| 测试项 | Noodle | Docker Desktop | OrbStack | Kiri |
|---|---:|---:|---:|---:|
| `docker run --rm alpine true` | **14.7 ms** | 124.1 ms | 169.5 ms | 51.8 ms |
| 通过 Docker API 启动容器 | **2.0 ms** | 100.5 ms | 151.1 ms | 45.2 ms |
| 每秒启动容器数 | **153** | 18.5 | 12.1 | 27.2 |
| `docker build`（无缓存） | **196 ms** | 404 ms | 679 ms | 509 ms |
| 空闲时每秒唤醒次数 | **0** | 14.4 | 15.6 | 15.9 |
| `docker run --network none` | 14.0 ms | 89.0 ms | 118.2 ms | **13.0 ms** |
| 挂载目录缓存读取速度 | 7.6 GB/s | 4.6 GB/s | **31.9 GB/s** | 4.5 GB/s |

我们同样列出落后的项目：挂载目录读写速度落后于 OrbStack，`--network none` 略慢于 Kiri，小参数 GGUF 模型解码速度约慢于 Ollama 1.3 倍。完整数据和测试脚本见 [基准测试页面](https://getnoodle.dev/docs/benchmarks/#engines)。

## 核心功能

- **Noodle Containers**：基于 SwiftNIO 实现 Docker Engine API，使用 Apple Virtualization.framework 运行单个 Linux 虚拟机，虚拟机内使用仅 **361 KB 的静态 Zig PID 1** 启动容器（无需 containerd 或 runc）。支持 `docker`、Compose、Buildx、通过 Rosetta 运行 amd64 镜像、`*.localhost` 本地 HTTPS 域名、单节点 Kubernetes 以及独立 Linux 虚拟机。空闲时自动休眠。
- **Noodle Models**：通过内置的 `mlx-serve` 运行本地 GGUF 和 MLX 模型，提供兼容 OpenAI 和 Anthropic 的本地 API（`noodle model endpoint`），支持多模态对话、图片/语音/视频生成、快捷键呼出和外置硬盘存放模型。
- **Noodle Runners**：在你的 Mac 上运行一次性 GitHub Actions 自托管 Runner，支持 Linux 容器任务或原生 macOS（Xcode）任务。

## 开源协议

Apache-2.0。详见 [LICENSE](LICENSE) 和 [NOTICE](NOTICE)。
