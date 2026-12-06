# BOLT 跳转表派发聚簇实验镜像
# 构建: docker build -t bolt-jt-clustering -f Dockerfile.bolt .
# 运行: docker run --rm bolt-jt-clustering            # 15 轮
#       docker run --rm -e ROUNDS=30 bolt-jt-clustering
FROM dockerproxy.net/library/ubuntu:22.04

LABEL description="LLVM BOLT jump-table dispatch clustering experiment"
LABEL version="1.0"

COPY bin/ /opt/bolt/bin/
COPY workloads/ /opt/bolt/workloads/
COPY scripts/ /opt/bolt/scripts/
COPY patch-jt-dispatch-clustering.patch /opt/bolt/
COPY README.md /opt/bolt/

WORKDIR /opt/bolt
RUN chmod +x /opt/bolt/scripts/*.sh /opt/bolt/bin/*

ENTRYPOINT ["bash", "/opt/bolt/scripts/run_experiments.sh"]
