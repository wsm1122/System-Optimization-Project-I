# BOLT 跳转表派发聚簇 · 实验镜像

## 内容

| 路径 | 说明 |
|---|---|
| `bin/llvm-bolt` | 基于 LLVM main (24.0.0git, commit 8932712d) 构建，含 `-jt-dispatch-clustering` |
| `bin/llvm-profdata` | profile 工具 |
| `workloads/` | 四个测试负载及其 profile：vm2（computed-goto 微基准）、lua、sqlite3、zstd |
| `scripts/run_experiments.sh` | 重写、正确性校验、交替计时一条龙 |
| `patch-jt-dispatch-clustering.patch` | 相对 main 的代码改动 |

## 运行

```bash
docker build -t bolt-jt-clustering -f Dockerfile.bolt .
docker run --rm bolt-jt-clustering                 # 每负载 15 轮，约 5 分钟
docker run --rm -e ROUNDS=30 bolt-jt-clustering    # 30 轮
docker run --rm -e CPU=4 bolt-jt-clustering        # 绑定到 4 号核
```

输出示例：

```
workload   ctl(ms)    jtc(ms)    ratio
vm2        754        748        0.9920
lua        2730       2722       0.9971
sqlite3    2083       2085       1.0010
zstd       2546       2548       1.0009
```

`ratio < 1` 表示开启聚簇后更快。正确性由脚本自动校验（原程序 / ctl / jtc 三者输出必须一致）。

## 负载说明

- **vm2**：手写 computed-goto 解释器（64 个 opcode，handler 相互独立），用于验证机制上限
- **lua 5.4.7**：解释器循环约 16 KB
- **sqlite3**：VDBE 约 48 KB
- **zstd**：无 switch 的负例

所有负载均以 `-O2 -g -Wl,--emit-relocs` 构建，`profile` 由 BOLT instrumentation 采集。

## 复现宿主环境

宿主需要：x86-64 Linux、约 128 GB 磁盘（LLVM 源码 2.9 GB + 构建 2.2 GB）、gcc 11+、cmake 3.31+、ninja。

```bash
cmake -G Ninja ../llvm-project-main/llvm \
  -DCMAKE_BUILD_TYPE=Release -DLLVM_ENABLE_PROJECTS="bolt;clang;lld" \
  -DLLVM_TARGETS_TO_BUILD=X86 -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF \
  -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_INCLUDE_TESTS=ON -DCMAKE_C_COMPILER=gcc \
  -DCMAKE_CXX_COMPILER=g++
ninja llvm-bolt
```
