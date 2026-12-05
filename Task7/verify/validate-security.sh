#!/usr/bin/env bash
# Проверка, что действуют оба механизма: Pod Security Admission и OPA Gatekeeper.
# Gatekeeper проверяется отдельно в namespace без меток PodSecurity: там поды может остановить только он.
set -uo pipefail
cd "$(dirname "$0")/.."

fail=0
ok()  { echo "OK   $*"; }
bad() { echo "FAIL $*"; fail=1; }

echo "== Pod Security Admission"
lvl=$(kubectl get ns audit-zone -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')
[ "$lvl" = restricted ] && ok "audit-zone: pod-security.kubernetes.io/enforce=restricted" || bad "audit-zone: enforce=$lvl"

echo
echo "== OPA Gatekeeper"
kubectl -n gatekeeper-system wait --for=condition=Ready pod -l control-plane=controller-manager --timeout=60s >/dev/null \
  && ok "контроллер Gatekeeper запущен" || bad "контроллер Gatekeeper не готов"
kubectl get validatingwebhookconfiguration gatekeeper-validating-webhook-configuration >/dev/null 2>&1 \
  && ok "validating webhook Gatekeeper зарегистрирован" || bad "нет validating webhook Gatekeeper"
for t in k8sdenyprivileged k8sdenyhostpath k8srequirenonrootreadonly; do
  created=$(kubectl get constrainttemplate "$t" -o jsonpath='{.status.created}' 2>/dev/null)
  [ "$created" = true ] && ok "ConstraintTemplate $t создан" || bad "ConstraintTemplate $t: created=$created"
done
for c in k8sdenyprivileged/deny-privileged k8sdenyhostpath/deny-hostpath k8srequirenonrootreadonly/require-nonroot-readonly; do
  action=$(kubectl get "$c" -o jsonpath='{.spec.enforcementAction}' 2>/dev/null)
  violations=$(kubectl get "$c" -o jsonpath='{.status.totalViolations}' 2>/dev/null)
  [ "$action" = deny ] && ok "Constraint $c: enforcementAction=deny, нарушений в кластере (аудит): ${violations:-0}" \
    || bad "Constraint $c: enforcementAction=$action"
done

echo
echo "== Gatekeeper отклоняет нарушения в namespace без PodSecurity (gk-check)"
kubectl create namespace gk-check --dry-run=client -o yaml | kubectl apply -f - >/dev/null
to_ns() { sed 's/namespace: audit-zone/namespace: gk-check/' "$1"; }

for f in insecure-manifests/*.yaml; do
  if out=$(to_ns "$f" | kubectl apply --dry-run=server -f - 2>&1); then
    bad "$f принят Gatekeeper: $out"
  else
    echo "$out" | grep -q "admission webhook \"validation.gatekeeper.sh\" denied" \
      && ok "$f отклонён Gatekeeper: $(echo "$out" | grep -o '\[[a-z-]*\][^[]*' | tr '\n' ' ')" \
      || bad "$f отклонён не Gatekeeper: $out"
  fi
done

# Под, безопасный во всём, кроме readOnlyRootFilesystem: false — ловит только правило Gatekeeper
if out=$(to_ns secure-manifests/03-secure.yaml | sed 's/readOnlyRootFilesystem: true/readOnlyRootFilesystem: false/' \
          | kubectl apply --dry-run=server -f - 2>&1); then
  bad "под с readOnlyRootFilesystem: false принят"
else
  ok "под с readOnlyRootFilesystem: false отклонён: $(echo "$out" | grep -o '\[[a-z-]*\][^[]*' | tr '\n' ' ')"
fi

for f in secure-manifests/*.yaml; do
  if out=$(to_ns "$f" | kubectl apply --dry-run=server -f - 2>&1); then
    ok "$f проходит Gatekeeper"
  else
    bad "$f отклонён: $out"
  fi
done
kubectl delete namespace gk-check --wait=false >/dev/null

echo
[ "$fail" -eq 0 ] && echo "validate-security: все проверки пройдены" || { echo "validate-security: есть ошибки" >&2; exit 1; }
