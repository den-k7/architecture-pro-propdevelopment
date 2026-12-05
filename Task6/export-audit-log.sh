#!/usr/bin/env bash
# Выгрузка /var/log/audit.log из kube-apiserver Minikube на хост (в ./audit.log).
# kube-apiserver пишет журнал в файловую систему своего контейнера; в Minikube с containerd
# она доступна на узле по пути rootfs контейнера.
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash на Windows не должен переписывать пути /run/...

OUT=${1:-audit.log}
minikube ssh -- 'id=$(sudo crictl ps --name kube-apiserver -q | head -1); sudo cat /run/containerd/io.containerd.runtime.v2.task/k8s.io/$id/rootfs/var/log/audit.log' | tr -d '\r' > "$OUT"
echo "Сохранено $(wc -l < "$OUT") событий в $OUT"
