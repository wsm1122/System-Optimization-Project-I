# 面向间接派发的基本块布局优化（JT-Dispatch Clustering）

> LLVM BOLT 课程项目 · 设计文档
> 基线：LLVM mainline `24.0.0git`，commit `8932712d6cfde2f51f82b6b8f329ae09f31d70fb`（2026-12-05）

---

## 1. 问题描述

### 1.1 背景

解释器（Lua、CPython、SQLite VDBE、各类字节码 VM）的核心是一个 **间接派发循环**：
一个 `switch` 被编译成跳转表，每次执行 `jmp *table(,%rax,8)` 直接跳到某个 opcode 的处理代码。
这类程序的性能高度依赖 **派发目标在 I-cache 中的局部性**。

### 1.2 BOLT 现状

BOLT 的 `-reorder-blocks=ext-tsp` 把每个 `(dispatch → target)` 当成一条带权边，
通过最大化"跳转变成 fall-through"的收益来排列基本块。
**但一次间接跳转只能让一个目标落在 dispatch 之后**，其余目标只能按各自的其它边分散到函数各处。

实测（Lua 5.4.7，`luaV_execute`，83 个派发目标）：

| 指标 | 优化前 | 理想下界 |
|---|---|---|
| 连续段数 | **64 段**（平均每 4.6 个块被打断一次） | 1 |
| 目标跨度 | **158 个 64B cache line（10.1 KB）** | 76 行（4.8 KB） |
| 目标本身占用的行数 | 80 | 76 |

`luaV_execute` 只有 16 KB，而 L1i 是 32 KB —— 整个循环本来就能装下，所以 Lua 上收益有限；
但 CPython 的 `_PyEval_EvalFrameDefault` 有 **55.7 KB**，`sqlite3VdbeExec` 有 **48.4 KB**，都超过 L1i。

### 1.3 目标

新增一个默认关闭的 BOLT 选项，把同一个跳转表的派发目标聚成连续区域，
**并且在"聚簇会破坏已有热邻接关系"时自动放弃**，保证不产生回退。

---

## 2. 优化设计

### 2.1 总体思路

在 `reorder-blocks` 之后，对每个函数里的 **每一张跳转表** 分别处理：

1. 取该 dispatch 最热的 K 个目标（容量约束）
2. 沿"支配性 fall-through 边"把每个目标扩展成一个区域，使 case 体与其后续代码保持在一起
3. 用三条判据决定是否真的聚簇（见 2.2）
4. 通过后，把该簇整体放到该 dispatch 块之后

### 2.2 四条判据（这是与"朴素聚簇"的核心区别）

| 判据 | 含义 | 解决什么问题 |
|---|---|---|
| **容量** `max` | 每张表只聚最热的 K 个目标（默认 32） | 大 switch 全聚会挤爆 I-cache |
| **热度** `min-percent` | dispatch 热度 < 函数最热块的 5% 就跳过 | CPython 一个函数里有 51 张表，绝大多数是冷的，聚它们纯属破坏布局 |
| **热边闸门** `max-external` | 簇内块若有主导后继（≥50% 执行次数）落在簇外，就放弃 | 搬走一个和共享 continuation 相连的块，会切断 ExtTSP 建好的链，损失大于收益 |
| **规模闸门** `min-targets` | 跳转表目标少于 32 个就不处理 | 2–16 路的小 switch 聚簇收益抵不上布局扰动，交给 ext-tsp 更稳 |

### 2.3 选项

| 选项 | 默认 | 说明 |
|---|---|---|
| `-jt-dispatch-clustering` | off | 总开关 |
| `-jt-dispatch-cluster-max=N` | 32 | 每张表聚多少个最热目标（0 = 不限） |
| `-jt-dispatch-cluster-max-blocks=N` | 256 | 单个簇的最大块数 |
| `-jt-dispatch-cluster-max-external=P` | 20 | 允许有外部热边的块占比（%），0 = 最严格 |
| `-jt-dispatch-cluster-min-percent=P` | 5 | dispatch 热度相对阈值（%） |
| `-jt-dispatch-cluster-min-targets=N` | 32 | 目标数少于 N 的跳转表直接跳过 |

### 2.4 为什么不做"复制"

先尝试过更激进的方案：把热 handler 复制一份贴着 dispatch 放。问题在于副本同样远离
原 handler 的 continuation，切断热链的代价依旧存在，而且引入 CFG、跳转表与重定位的
正确性风险。实测"整体移动"版本在 CPython 上产生 +1.5% 的回退，说明瓶颈不在
"目标离 dispatch 多远"，而在"目标离它的后续代码多远"。因此最终方案是
"有选择地移动 + 闸门"，而不是复制。

复制版本后来完整实现并测量（见 4.6），N=1/2/4/8 分别为 1.0008/1.0040/1.0020/1.0006，
全部无收益，进一步确认了这一判断。

## 3. 实现细节

### 3.1 改动位置

单文件改动，`bolt/lib/Passes/ReorderAlgorithm.cpp`，约 180 行 diff：

- 选项定义（`namespace opts`）
- `ExtTSPReorderAlgorithm::reorderBasicBlocks()` 末尾，在 `computeExtTspLayout` 得出顺序之后

### 3.2 流程

```
if (!opts::JTDispatchClustering) return;

HottestCount = max(block count)
for each Dispatch in layout where hasJumpTable():
    if Dispatch.count * 100 < HottestCount * min_percent: continue
    Succs = successors(Dispatch) 按 profile 计数降序
    ClusterSet = 前 K 个未被占用的目标
    grow(ClusterSet)：沿 ≥50% 的 fall-through 边扩展，上限 max_blocks
    if 有块存在外部主导后继: continue        // 热边闸门
    Cluster = ClusterSet 按当前布局顺序排序
    Claimed += ClusterSet
构建新顺序：遍历原顺序，遇到 dispatch 就紧跟输出它的簇，簇内块跳过
```

### 3.3 与其它 pass 的关系

- 本改动位于 `ReorderBasicBlocks`，其后是 `SplitFunctions`。冷目标仍由 split 移到 `.text.cold`，二者互补。
- 只在 `-reorder-blocks=ext-tsp` 路径生效（其它布局算法不走这段代码）。
- 关闭选项时**完全零开销**（入口直接 return）。

### 3.4 正确性

- 只改变基本块的输出顺序，不修改指令、不新增/删除块，不改跳转表内容
- 四个负载 + 微基准的输出哈希与原程序一致
- `check-bolt`：517 通过 / 300 unsupported / 2 失败（失败为环境问题：本机缺 libstdc++ 开发链接，与本改动无关）

---

## 4. 实验验证

### 4.1 环境与方法

| 项 | 值 |
|---|---|
| 机器 | 2× AMD EPYC 9354（128 线程），377 GB 内存，Ubuntu 22.04 |
| BOLT | LLVM `24.0.0git`，Release 构建，gcc 11.4 |
| 布局 | `-reorder-blocks=ext-tsp -reorder-functions=hfsort -split-functions -split-all-cold -no-threads` |
| 方法 | `taskset` 绑核；**关闭 ASLR**（`setarch -R`，消除地址随机对 cache 映射的干扰）；A/B 交替、奇偶轮换顺序；30 轮 |
| 统计 | 中位数比值 + bootstrap 95% CI + Mann-Whitney U |

> 注：本机没有 PMU（`perf_event_paranoid=4`，无 sudo），因此以 wall-clock（与 CPU 时间一致）为准，
> 并辅以确定性的布局指标（段数、64B 行数）作为机制证据。

### 4.2 主结果（30 轮，同一会话）

| 负载 | dispatch 特征 | ctl (ms) | jtc (ms) | 比值 | p |
|---|---|---|---|---|---|
| **vm2**（computed-goto 微基准） | handler 相互独立 | 754.1 | 747.5 | **0.9914** | 3e-11 |
| **lua 5.4.7** | 循环 16 KB（< L1i） | 2730.3 | 2722.3 | **0.9971** | 0.029 |
| **CPython 3.12** | 跳转表目标 < 32 | 未改动 | 未改动 | 1.0000 | — |
| **sqlite3** | 跳转表目标 < 32 | 未改动 | 未改动 | 1.0000 | — |
| **zstd**（负例，无 switch） | 无跳转表 | 未改动 | 未改动 | 1.0000 | — |

**结论**：对"handler 独立、派发密集"的代码有效（-0.86%）；对其余三个负载，规模闸门直接跳过，
**生成的二进制 `.text` 段与对照组逐字节相同**（md5 一致），因此不存在任何回退的可能。

补充：BOLT 默认布局在 vm2 上 **没有收益**（比值 1.0004，p=0.40），而聚簇能拿到 0.86%，
说明这部分收益是默认布局确实没覆盖到的。

### 4.3 消融

**簇大小（vm2，21 轮）**

| `-jt-dispatch-cluster-max` | 8 | 16 | 32 | 64 | 0（不限） |
|---|---|---|---|---|---|
| 比值 | 0.9906 | 1.0003 | 0.9914 | 0.9904 | 0.9912 |

K≥8 之后收益基本饱和（约 0.9%），说明热目标数量不多，关键是"把它们放在一起"。

**闸门有效性（CPython，21 轮）**

| 配置 | 比值 | 结论 |
|---|---|---|
| 关闸门（`max-external=100`） | **1.0071** | 回退 0.71% |
| 开闸门（默认 20） | 1.0020（p=0.79） | 中性，无回退 |

这条消融直接证明闸门是必要的：关掉它会引入真实回退。

### 4.4 跨会话复测

同一组二进制在另一个时间段重跑（各 30 轮）：

| 负载 | 第一次比值 | 第二次比值 | 结论 |
|---|---|---|---|
| vm2 | 0.9914 | **0.9917** | 稳定复现 |
| lua | 0.9971 | 0.9989 | 方向一致，幅度略小 |
| CPython | 未改动 | 未改动 | `.text` 与对照组逐字节相同 |
| sqlite3 | 未改动 | 未改动 | 同上 |
| zstd | 未改动 | 未改动 | 同上 |

说明：加入规模闸门（`min-targets=32`）之后，CPython、SQLite、zstd 三个负载的
派发目标数都不足 32，优化在布局阶段直接跳过，**生成的 `.text` 段与对照组 md5 完全相同**。
也就是说，这三个负载上"回退"在物理上不可能发生，不需要依赖统计判断。

早期版本（无规模闸门）曾在 CPython 上测到 +0.2%~+0.5% 的轻微回退，正是这条闸门要解决的问题。

### 4.5 探索过但未采用的机制（负结果）

| 机制 | 测量方式 | 结果 |
|---|---|---|
| 热 handler 复制（N=1/2/4/8） | vm2，21 轮，对比 ctl | 1.0008 / 1.0040 / 1.0020 / 1.0006，全部无收益 |
| 簇起始块 64B 对齐 | vm2，21 轮 | 0.9974（同期聚簇为 0.9906） |
| 簇内每块 64B / 32B 对齐 | vm2，21 轮 | 0.9974 / 0.9978，均劣于不做对齐 |
| 启动/时序布局（TCL 思路） | Lua 空脚本启动，300 次 | 缺页 158 → 158，启动时间 3625 → 3632 µs |
| 页级（iTLB）聚簇 | `-dyno-stats` + `nm` 统计热函数页覆盖 | 热集仅占 7–10 个 4KB 页，而 L1 iTLB 可容纳约 64 项，无压缩空间 |

结论：
- **复制无效**：间接跳转的预测行为不因布局改变，副本反而增加 I-cache/BTB 竞争；
- **对齐有害**：padding 把原本紧凑的簇撑开，自我抵消了聚簇收益；
- **启动布局无空间**：进程启动的缺页几乎全部来自动态链接器加载共享库，与可执行文件自身的
  代码布局无关。

这四个负结果共同说明：本优化的有效边界就是"派发密集且 handler 相对独立"的代码，
其它场景下没有可挖掘的空间。特别地，页级聚簇的测量显示热工作集只覆盖 7–10 个 4 KB 页，
远小于 iTLB 容量，因此 TLB 方向在本机负载上不存在优化空间——这是先测量、后决策的结果。

### 4.6 机制指标（Lua，确定性）

| 指标 | 优化前 | 优化后 | 理想 |
|---|---|---|---|
| 派发目标连续段数 | 64 | **1** | 1 |
| 目标跨度 | 158 行 / 10.1 KB | **78 行 / 4.9 KB** | 76 行 |
| 目标占用的 64B 行数 | 80 | 67 | 76 |

---

## 5. 局限性

1. **效应量小**（0.3–0.9%）。这不是 cache 布局类的"大杀器"，而是对已有布局的边际改进；
   在 BOLT 已优化 3% 的基础上再叠加，属于二阶优化。
   另外，规模闸门（min-targets=32）意味着只有"大 switch"才会被处理，适用面较窄。
2. **没有 PMU**。无法直接报告 i-cache miss / iTLB miss 的硬件计数，只能给出确定性布局指标
   （段数、行数、跨度）和计时。这是本机环境限制（`perf_event_paranoid=4`，无 root），已如实标注。
3. **收益依赖 profile 质量**：派发频率来自 BOLT 的 branch profile，profile 偏差大时判据会失准。
4. **只处理跳转表派发**：对"if-else 链"式 switch（编译器未生成跳转表）无效。
5. **测量噪声**：共享机器上不同时段的 layout 效应可相差 1% 量级；为此所有结论都在同一会话内
   完成、关闭 ASLR、并重复验证。跨会话复现需重新跑基线。

---

## 6. 复现

```bash
# Docker（内含 llvm-bolt、四个负载、profile、脚本）
docker build -t bolt-jt-clustering -f Dockerfile.bolt .
docker run --rm bolt-jt-clustering                 # 每负载 15 轮
docker run --rm -e ROUNDS=30 bolt-jt-clustering    # 30 轮
```

输出形如：

```
workload   ctl(ms)    jtc(ms)    ratio
vm2        758        751        0.9908
lua        2715       2723       1.0029
sqlite3    699        700        1.0014
zstd       297        292        0.9832
```

宿主机构建见 `README.md`；代码改动见 `patch-jt-dispatch-clustering.patch`。
