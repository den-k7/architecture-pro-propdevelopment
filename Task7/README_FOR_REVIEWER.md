# Задание 7. Аудит и обеспечение соответствия политике безопасности контейнеров

Защита строится на двух независимых механизмах:

1. **Pod Security Admission** — встроен в Kubernetes. Namespace `audit-zone` помечен уровнем `restricted`
   (`enforce`, `audit`, `warn`).
2. **OPA Gatekeeper** — три ConstraintTemplate и три Constraint с `enforcementAction: deny`. Действуют во всех
   namespace, кроме системных, поэтому защищают и те namespace, где PodSecurity не настроена.

| Правило | PodSecurity `restricted` | Gatekeeper |
| --- | --- | --- |
| Нельзя `privileged: true` | да | `K8sDenyPrivileged` / `deny-privileged` |
| Только `runAsNonRoot: true`, запрет UID 0 | да | `K8sRequireNonRootReadOnly` / `require-nonroot-readonly` |
| `readOnlyRootFilesystem: true` обязательно | **нет** (в `restricted` такого требования нет) | `K8sRequireNonRootReadOnly` / `require-nonroot-readonly` |
| Запрет `hostPath` | да | `K8sDenyHostPath` / `deny-hostpath` |

## Структура

| Путь | Назначение |
| --- | --- |
| `01-create-namespace.yaml` | Namespace `audit-zone` с PodSecurity `restricted` |
| `insecure-manifests/` | Три пода с нарушениями: `privileged`, `hostPath`, UID 0 |
| `secure-manifests/` | Исправленные поды (см. ниже) |
| `gatekeeper/constraint-templates/` | Rego-шаблоны правил |
| `gatekeeper/constraints/` | Ограничения на основе шаблонов |
| `verify/verify-admission.sh` | В `audit-zone` небезопасные поды отклоняются, безопасные создаются и запускаются |
| `verify/validate-security.sh` | PSA включён; Gatekeeper запущен, шаблоны и ограничения активны; в namespace без PodSecurity Gatekeeper сам отклоняет нарушения, включая `readOnlyRootFilesystem: false` |
| `audit-policy.yaml` | Политика аудита kube-apiserver: поды в `audit-zone`, изменения политик Gatekeeper, меток PodSecurity и webhook-ов |

Что изменено в безопасных манифестах:

- образ `nginxinc/nginx-unprivileged` (пользователь nginx, UID 101, порт 8080) вместо `nginx`, которому нужен root;
- `runAsNonRoot: true`, `runAsUser: 101`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`,
  `seccompProfile: RuntimeDefault`;
- `readOnlyRootFilesystem: true`, а для временных файлов nginx — том `emptyDir` в `/tmp`;
- `privileged` выключен, вместо `hostPath` — `emptyDir`.

## Как проверить

Команды выполняются из каталога `Task7`. Нужны Minikube и kubectl.

```shell
minikube start

# 1. Namespace с PodSecurity restricted
kubectl apply -f 01-create-namespace.yaml

# 2–3. Небезопасные манифесты отклоняются PodSecurity (ожидается Forbidden: violates PodSecurity "restricted:latest")
kubectl apply -f insecure-manifests/

# 5. Gatekeeper
kubectl apply -f https://raw.githubusercontent.com/open-policy-agent/gatekeeper/v3.18.2/deploy/gatekeeper.yaml
kubectl -n gatekeeper-system wait --for=condition=Ready pod --all --timeout=300s
kubectl apply -f gatekeeper/constraint-templates/
kubectl wait --for=jsonpath='{.status.created}'=true constrainttemplate --all --timeout=120s
kubectl apply -f gatekeeper/constraints/

# Проверки (4 — безопасные манифесты из secure-manifests/ создаются в verify-admission.sh)
bash verify/verify-admission.sh
bash verify/validate-security.sh
```

### Аудит

Чтобы журналировать попытки создания подов и изменения политик, кластер запускается с `audit-policy.yaml`.
Minikube копирует `~/.minikube/files` на узел, а `/etc/ssl/certs` смонтирован в kube-apiserver:

```shell
mkdir -p ~/.minikube/files/etc/ssl/certs
cp audit-policy.yaml ~/.minikube/files/etc/ssl/certs/audit-policy.yaml
minikube start \
  --extra-config=apiserver.audit-policy-file=/etc/ssl/certs/audit-policy.yaml \
  --extra-config=apiserver.audit-log-path=/var/log/audit.log
```

Отклонённые поды в журнале — события `create pods` с кодом 403 и аннотацией
`pod-security.kubernetes.io/enforce-policy` или с сообщением `validation.gatekeeper.sh`. Кроме того, PodSecurity с
меткой `audit: restricted` пишет нарушения в аннотацию `pod-security.kubernetes.io/audit-violations`, а Gatekeeper
периодически проверяет существующие объекты (поле `status.totalViolations` у каждого Constraint).

## Результат прогона (Minikube 1.39, Kubernetes 1.37, Gatekeeper 3.18.2)

PodSecurity до установки Gatekeeper:

```
pods "pod-privileged" is forbidden: violates PodSecurity "restricted:latest": privileged (container "nginx" must not set securityContext.privileged=true), ...
pods "pod-hostpath" is forbidden: violates PodSecurity "restricted:latest": ... restricted volume types (volume "host-root" uses restricted volume type "hostPath"), ...
pods "pod-root-user" is forbidden: violates PodSecurity "restricted:latest": ... runAsNonRoot != true (container "nginx" must not set securityContext.runAsNonRoot=false), runAsUser=0 (container "nginx" must not set runAsUser=0), ...
```

`verify/verify-admission.sh`:

```
== Небезопасные манифесты (ожидается отказ)
OK   insecure-manifests/01-privileged-pod.yaml отклонён
OK   insecure-manifests/02-hostpath-pod.yaml отклонён
OK   insecure-manifests/03-root-user-pod.yaml отклонён
== Безопасные манифесты (ожидается успешное создание и запуск)
OK   secure-manifests/01-secure.yaml: pod/pod-privileged-fixed created
OK   secure-manifests/02-secure.yaml: pod/pod-hostpath-fixed created
OK   secure-manifests/03-secure.yaml: pod/pod-root-user-fixed created
NAME                   READY   STATUS    RESTARTS   AGE
pod-hostpath-fixed     1/1     Running   0          10s
pod-privileged-fixed   1/1     Running   0          10s
pod-root-user-fixed    1/1     Running   0          10s
verify-admission: все проверки пройдены
```

`verify/validate-security.sh`:

```
== Pod Security Admission
OK   audit-zone: pod-security.kubernetes.io/enforce=restricted
== OPA Gatekeeper
OK   контроллер Gatekeeper запущен
OK   validating webhook Gatekeeper зарегистрирован
OK   ConstraintTemplate k8sdenyprivileged создан
OK   ConstraintTemplate k8sdenyhostpath создан
OK   ConstraintTemplate k8srequirenonrootreadonly создан
OK   Constraint k8sdenyprivileged/deny-privileged: enforcementAction=deny, нарушений в кластере (аудит): 0
OK   Constraint k8sdenyhostpath/deny-hostpath: enforcementAction=deny, нарушений в кластере (аудит): 0
OK   Constraint k8srequirenonrootreadonly/require-nonroot-readonly: enforcementAction=deny, нарушений в кластере (аудит): 0
== Gatekeeper отклоняет нарушения в namespace без PodSecurity (gk-check)
OK   insecure-manifests/01-privileged-pod.yaml отклонён Gatekeeper: [deny-privileged] контейнер nginx: privileged: true запрещён ...
OK   insecure-manifests/02-hostpath-pod.yaml отклонён Gatekeeper: [deny-hostpath] том host-root: hostPath (/) запрещён ...
OK   insecure-manifests/03-root-user-pod.yaml отклонён Gatekeeper: [require-nonroot-readonly] контейнер nginx: запуск от root (UID 0) запрещён ...
OK   под с readOnlyRootFilesystem: false отклонён: [require-nonroot-readonly] контейнер nginx: обязателен readOnlyRootFilesystem: true
OK   secure-manifests/01-secure.yaml проходит Gatekeeper
OK   secure-manifests/02-secure.yaml проходит Gatekeeper
OK   secure-manifests/03-secure.yaml проходит Gatekeeper
validate-security: все проверки пройдены
```

Почему Gatekeeper проверяется в отдельном namespace: в `audit-zone` PodSecurity отклоняет под раньше, чем запрос
доходит до webhook Gatekeeper, и сообщение всегда приходит от PodSecurity. В namespace без меток PodSecurity остаётся
только Gatekeeper — так видно, что он применяет ограничения сам.
