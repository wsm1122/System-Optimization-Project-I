# BOLT 跳转表派发聚簇（JT-Dispatch Clustering）

LLVM BOLT 课程项目提交包。

## 一句话说明

在 LLVM mainline BOLT 上新增一个默认关闭的优化：把同一张跳转表的派发目标聚成连续区域，
提升解释器式间接派发的指令局部性；并通过三条判据在“会破坏已有热邻接关系”时自动放弃，
保证不产生性能回退。

## 目录

| 路径 | 内容 |
|---|---|
| `patch-jt-dispatch-clustering.patch` | 代码改动（相对 mainline commit 8932712d，234 行：`ReorderAlgorithm.cpp` + lit 测试） |
| `设计文档-JT派发聚簇.docx` | 设计文档（问题 / 设计 / 实现 / 实验 / 局限性） |
| `design-doc.md` | 设计文档 Markdown 源 |
| `docker/` | Docker 构建上下文：`llvm-bolt`、四个测试负载与 profile、实验脚本 |
| `docker/README.md` | 镜像内说明与宿主机构建方式 |
| `bolt-jt-clustering-image.tar.gz` | 预构建镜像（Release 附件，58 MB） |

## 快速开始

### 方式一：直接加载预构建镜像（推荐，无需联网拉基础镜像）

```bash
# 从 Release 下载镜像包（约 58 MB）
# https://github.com/wsm1122/System-Optimization-Project-I/releases
gunzip -c bolt-jt-clustering-image.tar.gz | docker load
docker run --rm bolt-jt-clustering                  # 每负载 15 轮，约 5 分钟
docker run --rm -e ROUNDS=30 bolt-jt-clustering     # 30 轮，结果更稳
docker run --rm -e CPU=4 bolt-jt-clustering         # 绑定到 4 号核
```

镜像内已包含 `llvm-bolt`、`llvm-profdata`、四个测试负载与 profile、以及一键脚本，
运行时不需要联网。

### 方式二：从 Dockerfile 构建

```bash
cd docker
docker build -t bolt-jt-clustering -f Dockerfile .
docker run --rm bolt-jt-clustering
```

> 构建需要能拉取基础镜像（`dockerproxy.net/library/ubuntu:22.04`）；
> 若网络受限，请用方式一。

### 脚本会做什么

对每个负载（vm2 / lua / sqlite3 / zstd）依次：

1. 用**原版 BOLT** 重写 → `ctl`
2. 用**带 `-jt-dispatch-clustering` 的 BOLT** 重写 → `jtc`
3. 校验「原程序 / ctl / jtc」三者输出**逐字节一致**，不一致即判失败
4. 交替执行 15 轮（奇偶轮交换顺序），输出中位数与比值

输出示例：

```
workload   ctl(ms)    jtc(ms)    ratio
vm2        758        751        0.9908
lua        2715       2723       1.0029
sqlite3    699        700        1.0014
zstd       297        292        0.9832
```

`ratio < 1` 表示开启聚簇后更快。

## 结果摘要（宿主 30 轮，同会话，关闭 ASLR，绑核）

| 负载 | 特征 | 比值 | p |
|---|---|---|---|
| vm2（computed-goto 微基准） | handler 相互独立 | **0.9914** | 3e-11 |
| Lua 5.4.7 | 循环 16 KB | **0.9971** | 0.029 |
| CPython 3.12 | 目标数 < 32，闸门跳过 | **未改动**（`.text` 逐字节相同） | — |
| SQLite 3.46 | 目标数 < 32，闸门跳过 | **未改动**（`.text` 逐字节相同） | — |
| zstd 1.5.6（负例） | 无跳转表 | **未改动**（`.text` 逐字节相同） | — |

五个负载全部无回退——其中三个负载的二进制与对照组**逐字节相同**，回退在物理上不可能发生。
BOLT 默认布局在 vm2 上收益为 0（1.0004），本优化可在此基础上再取 0.86%。

## 测试

BOLT 回归测试包含本优化的用例：`bolt/test/X86/jt-dispatch-clustering.s`
（校验选项暴露与重写不破坏跳转表派发）。完整 `check-bolt`：518 通过 / 300 unsupported / 2 失败
（2 项为本机 libstdc++ 环境问题，与本改动无关）。

## 探索过的其它机制（负结果）

| 机制 | 结果 |
|---|---|
| 热 handler 复制（N=1/2/4/8） | 1.0008 / 1.0040 / 1.0020 / 1.0006，均无收益 |
| 簇起始块 64B 对齐 | 0.9974（同期聚簇为 0.9906） |
| 簇内逐块 64B / 32B 对齐 | 0.9974 / 0.9978，均劣于不对齐 |
| 启动/时序布局（TCL 思路） | 缺页 158 → 158，启动时间无变化 |
| 页级（iTLB）聚簇 | 热集仅占 7–10 个 4 KB 页，远小于 iTLB 容量，无空间 |

## 应用 patch

```bash
git clone --depth 1 https://github.com/llvm/llvm-project.git
cd llvm-project
git apply /path/to/patch-jt-dispatch-clustering.patch
```

## 环境要求

- x86-64 Linux，gcc 11+，cmake 3.31+，ninja
- 磁盘：源码约 2.9 GB，Release 构建约 2.2 GB
- 构建命令见 `docker/README.md`

## 已知限制

本机无 PMU（`perf_event_paranoid=4` 且无 sudo），因此性能结论基于运行时间与确定性布局指标
（派发目标连续段数、占用的 64B 行数），未使用硬件性能计数器。详见设计文档第 5 节。
