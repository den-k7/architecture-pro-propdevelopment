#!/usr/bin/env bash
# Привязка ролей к группам пользователей и проверка прав.
set -euo pipefail

# Платформенные роли — на весь кластер
cat <<'EOF' | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: propdev-platform-admins
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-platform-admin}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:platform-admins"}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: propdev-security
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-security-auditor}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:security"}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: propdev-cluster-operators
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-cluster-operator}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:cluster-operators"}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: propdev-viewers
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-viewer}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:viewers"}
EOF

# Доменные роли — только в namespace своего домена
for ns in sales housing finance data; do
  cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: propdev-developers
  namespace: $ns
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-domain-developer}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:$ns-developers"}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: propdev-devops
  namespace: $ns
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: propdev-domain-devops}
subjects:
  - {apiGroup: rbac.authorization.k8s.io, kind: Group, name: "propdev:$ns-devops"}
EOF
done

# ---------- Проверка ----------
fail=0
check() {  # check <пользователь> <ожидание yes|no> <аргументы kubectl auth can-i...>
  local user=$1 want=$2; shift 2
  local got
  got=$(kubectl --context="$user" auth can-i "$@" 2>/dev/null || true)
  if [ "$got" = "$want" ]; then mark="OK  "; else mark="FAIL"; fail=1; fi
  printf '%s %-20s %-4s can-i %s\n' "$mark" "$user" "$want" "$*"
}

echo
echo "Проверка прав под контекстами пользователей:"
check anna-platform        yes '*' '*' --all-namespaces
check ivan-security        yes get secrets -n kube-system
check ivan-security        no  delete pods -n sales
check oleg-ops             yes create namespaces
check oleg-ops             yes patch nodes
check oleg-ops             no  get secrets -n kube-system
check oleg-ops             no  create rolebindings -n sales
check oleg-ops             no  create pods --subresource=exec -n sales
check maria-analyst        yes list pods --all-namespaces
check maria-analyst        no  get secrets -n sales
check maria-analyst        no  create deployments -n sales
check maria-analyst        no  get pods --subresource=log -n sales
check petr-sales-dev       yes create deployments -n sales
check petr-sales-dev       no  get secrets -n sales
check petr-sales-dev       no  create deployments -n housing
check petr-sales-dev       no  create pods --subresource=exec -n sales
check nikita-sales-devops  yes get secrets -n sales
check nikita-sales-devops  yes create pods --subresource=exec -n sales
check nikita-sales-devops  no  get secrets -n finance
check nikita-sales-devops  no  create rolebindings -n sales

echo
echo "Реальный запрос под пользователем maria-analyst (просмотр разрешён):"
kubectl --context=maria-analyst get namespaces -l propdev/domain
echo
echo "Реальный запрос под пользователем maria-analyst (секреты запрещены):"
kubectl --context=maria-analyst get secrets -n sales || true

[ "$fail" -eq 0 ] && echo && echo "Все проверки пройдены" || { echo; echo "Есть расхождения" >&2; exit 1; }
