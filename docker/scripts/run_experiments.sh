#!/bin/bash
# BOLT 跳转表派发聚簇（--jt-dispatch-clustering）实验脚本
#
# 用法:
#   ./run_experiments.sh            # 默认每负载 15 轮
#   ROUNDS=30 ./run_experiments.sh  # 自定义轮次
#
# 流程: 对每个负载，(1) 用原版 BOLT 重写 得到 ctl；(2) 加上聚簇选项重写
# 得到 jtc；(3) 校验两者输出与原程序一致；(4) 交替计时，输出中位数与比值。

set -uo pipefail
ROUNDS=${ROUNDS:-15}
CPU=${CPU:-0}
BOLT=./bin/llvm-bolt
FLAGS="-reorder-blocks=ext-tsp -reorder-functions=hfsort -split-functions -split-all-cold -no-threads"
WORK=./work
mkdir -p "$WORK"

build_input() {
  if [ ! -f "$WORK/input.txt" ]; then
    echo "[prep] 生成 zstd 测试输入 (256 MB) ..."
    for _ in $(seq 256); do cat workloads/seed.txt; done > "$WORK/input.txt"
  fi
  if [ ! -f "$WORK/sqlite-long.sql" ]; then
    echo "[prep] 生成 sqlite 长负载 (train.sql x20) ..."
    cat workloads/train.sql > "$WORK/sqlite-long.sql"
    printf "\nDROP TABLE orders;\n" >> "$WORK/sqlite-long.sql"
    for _ in $(seq 19); do
      cat workloads/train.sql >> "$WORK/sqlite-long.sql"
      printf "\nDROP TABLE orders;\n" >> "$WORK/sqlite-long.sql"
    done
  fi
}

median() { sort -n | awk '{a[NR]=$1} END{ if (NR%2) print a[(NR+1)/2]; else printf "%.0f\n", (a[NR/2]+a[NR/2+1])/2 }'; }

# run_one <exe> <case>  -> 打印该次运行的耗时(ms)
run_one() {
  local exe=$1 case=$2 t0 t1
  t0=$(date +%s%N)
  case $case in
    vm2)     taskset -c "$CPU" "$exe" 100000000 7 >/dev/null 2>&1 ;;
    lua)     taskset -c "$CPU" "$exe" workloads/compute.lua 1000000 42 >/dev/null 2>&1 ;;
    sqlite3) taskset -c "$CPU" "$exe" :memory: < "$WORK/sqlite-long.sql" >/dev/null 2>&1 ;;
    zstd)    taskset -c "$CPU" "$exe" -q -T1 -3 -c "$WORK/input.txt" >/dev/null 2>&1 ;;
  esac
  t1=$(date +%s%N)
  echo $(( (t1 - t0) / 1000000 ))
}

# output_of <exe> <case> -> stdout，用于正确性校验
output_of() {
  local exe=$1 case=$2
  case $case in
    vm2)     "$exe" 1000000 7 ;;
    lua)     "$exe" workloads/compute.lua 20000 42 ;;
    sqlite3) "$exe" :memory: < "$WORK/sqlite-long.sql" ;;
    zstd)    "$exe" -q -T1 -3 -c "$WORK/input.txt" | sha256sum | cut -d" " -f1 ;;
  esac
}

rewrite() { # <input> <profile> <output> [extra flags]
  local in=$1 prof=$2 out=$3 extra=${4:-}
  $BOLT "$in" -data="$prof" -o "$out" $FLAGS $extra >"$WORK/rewrite-$(basename "$out").log" 2>&1
  return $?
}

build_input
printf "%-10s %-10s %-10s %-8s\n" "workload" "ctl(ms)" "jtc(ms)" "ratio"
printf -- "--------------------------------------------------------\n"

for case in vm2 lua sqlite3 zstd; do
  bin=./workloads/$case
  prof=./workloads/$case.fdata
  ctl=$WORK/$case.ctl
  jtc=$WORK/$case.jtc

  echo "[build] $case ..."
  if ! rewrite "$bin" "$prof" "$ctl"; then echo "  rewrite ctl 失败"; continue; fi
  if ! rewrite "$bin" "$prof" "$jtc" "-jt-dispatch-clustering"; then echo "  rewrite jtc 失败"; continue; fi

  # 正确性: 原程序 / ctl / jtc 输出必须一致
  a=$(output_of "$bin" "$case" 2>/dev/null)
  b=$(output_of "$ctl" "$case" 2>/dev/null)
  c=$(output_of "$jtc" "$case" 2>/dev/null)
  if [ "$a" != "$b" ] || [ "$a" != "$c" ]; then
    echo "  [FAIL] $case 输出不一致"; continue
  fi

  # 计时: 交替执行，A/B 顺序每轮反转
  ctl_times=""; jtc_times=""
  for i in $(seq "$ROUNDS"); do
    if [ $((i % 2)) -eq 0 ]; then
      ctl_times="$ctl_times $(run_one "$ctl" "$case")"
      jtc_times="$jtc_times $(run_one "$jtc" "$case")"
    else
      jtc_times="$jtc_times $(run_one "$jtc" "$case")"
      ctl_times="$ctl_times $(run_one "$ctl" "$case")"
    fi
  done
  mc=$(echo "$ctl_times" | tr " " "\n" | grep -v "^$" | median)
  mj=$(echo "$jtc_times" | tr " " "\n" | grep -v "^$" | median)
  ratio=$(awk -v a="$mc" -v b="$mj" 'BEGIN{printf "%.4f", b/a}')
  printf "%-10s %-10s %-10s %-8s\n" "$case" "$mc" "$mj" "$ratio"
done

echo
echo "ratio < 1 表示聚簇更快。原始数据在 $WORK/rewrite-*.log"
