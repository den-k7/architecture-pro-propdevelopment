#!/usr/bin/env bash
# Проверка admission в audit-zone: небезопасные манифесты отклоняются, безопасные проходят и запускаются.
set -uo pipefail
cd "$(dirname "$0")/.."

fail=0
echo "== Небезопасные манифесты (ожидается отказ)"
for f in insecure-manifests/*.yaml; do
  if out=$(kubectl apply -f "$f" 2>&1); then
    echo "FAIL $f принят: $out"; fail=1
  else
    echo "OK   $f отклонён:"
    echo "$out" | sed 's/^/       /'
  fi
done

echo
echo "== Безопасные манифесты (ожидается успешное создание и запуск)"
for f in secure-manifests/*.yaml; do
  if out=$(kubectl apply -f "$f" 2>&1); then
    echo "OK   $f: $out"
  else
    echo "FAIL $f отклонён: $out"; fail=1
  fi
done
kubectl -n audit-zone wait --for=condition=Ready pod --all --timeout=180s || fail=1
kubectl -n audit-zone get pods

echo
[ "$fail" -eq 0 ] && echo "verify-admission: все проверки пройдены" || { echo "verify-admission: есть ошибки" >&2; exit 1; }
