#!/usr/bin/env bash
# Проверка сетевых политик: каждый под-сервис и под без метки обращаются ко всем сервисам.
# Клиенты — сами поды приложений (в образе nginx есть curl): тестовые поды с метками role попали бы
# в эндпоинты сервисов, потому что сервисы, созданные через kubectl run --expose, выбирают поды по role.
# Ожидание: доступ есть только внутри пар front-end <-> back-end-api и admin-front-end <-> admin-back-end-api.
set -uo pipefail

SERVICES=(front-end-app back-end-api-app admin-front-end-app admin-back-end-api-app)
CLIENTS=(front-end-app back-end-api-app admin-front-end-app admin-back-end-api-app test-no-label)

declare -A ALLOWED=(
  [front-end-app:back-end-api-app]=1 [back-end-api-app:front-end-app]=1
  [admin-front-end-app:admin-back-end-api-app]=1 [admin-back-end-api-app:admin-front-end-app]=1
)

kubectl run test-no-label --image=alpine --restart=Never --command -- sleep 600 >/dev/null
kubectl wait --for=condition=Ready pod/test-no-label --timeout=120s >/dev/null

request() {  # request <под-клиент> <сервис>
  if [ "$1" = test-no-label ]; then
    kubectl exec "$1" -- wget -qO- --timeout=2 "http://$2" >/dev/null 2>&1
  else
    kubectl exec "$1" -- curl -s -o /dev/null -m 2 "http://$2" >/dev/null 2>&1
  fi
}

fail=0
printf '%-24s' "клиент \\ сервис"; printf '%-24s' "${SERVICES[@]}"; echo
for c in "${CLIENTS[@]}"; do
  printf '%-24s' "$c"
  for s in "${SERVICES[@]}"; do
    if [ "$c" = "$s" ]; then printf '%-24s' "-"; continue; fi
    if request "$c" "$s"; then got=ok; else got=deny; fi
    want=$([ -n "${ALLOWED[$c:$s]:-}" ] && echo ok || echo deny)
    [ "$got" = "$want" ] && mark="$got" || { mark="$got(!)"; fail=1; }
    printf '%-24s' "$mark"
  done
  echo
done

kubectl delete pod test-no-label --now >/dev/null
[ "$fail" -eq 0 ] && echo "Результат совпадает с ожидаемым" || { echo "Есть расхождения, отмечены (!)" >&2; exit 1; }
