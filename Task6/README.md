# Задание 6. Аудит активности пользователей и обнаружение инцидентов

Артефакты для проверки:

| Файл | Что это |
| --- | --- |
| `analysis.md` | Отчёт по выявленным событиям |
| `audit-extract.json` | Выжимка из `audit.log` с подозрительными событиями |
| `filter-audit.py` | Скрипт фильтрации `audit.log` (Python 3, без внешних зависимостей) |

Для воспроизведения:

| Файл | Что это |
| --- | --- |
| `audit-policy.yaml` | Политика аудита из задания |
| `simulate-incident.sh` | Скрипт симуляции из задания |
| `export-audit-log.sh` | Выгрузка `/var/log/audit.log` из kube-apiserver Minikube на хост |

## Как воспроизвести

1. Подключить политику «снаружи». Minikube копирует содержимое `~/.minikube/files` на узел, а каталог
   `/etc/ssl/certs` уже смонтирован в под kube-apiserver. Поэтому файл кладём туда и указываем путь флагами
   `--extra-config`:

```shell
mkdir -p ~/.minikube/files/etc/ssl/certs
cp audit-policy.yaml ~/.minikube/files/etc/ssl/certs/audit-policy.yaml
minikube start \
  --extra-config=apiserver.audit-policy-file=/etc/ssl/certs/audit-policy.yaml \
  --extra-config=apiserver.audit-log-path=/var/log/audit.log
```

> В Git Bash на Windows перед командами нужно выполнить `export MSYS_NO_PATHCONV=1`, иначе пути `/etc/...` в аргументах
> будут переписаны на `C:/Program Files/Git/...`.

2. Запустить симуляцию:

```shell
bash simulate-incident.sh
```

3. Выгрузить журнал. kube-apiserver пишет `/var/log/audit.log` в файловую систему своего контейнера; в Minikube с
   containerd она доступна на узле:

```shell
bash export-audit-log.sh audit.log
```

4. Отфильтровать:

```shell
python3 filter-audit.py audit.log audit-extract.json
```

Вывод на прогоне, по которому составлен отчёт:

```
Событий ResponseComplete: 1124, подозрительных: 5 -> audit-extract.json

  forbidden              1
  impersonation          2
  pod-exec               1
  privileged-pod         1
  rbac-escalation        1
  secrets-access         1

2026-11-30T09:51:36.041499Z  impersonation         minikube-user действует от имени system:serviceaccount:secure-ops:monitoring: create selfsubjectaccessreviews, ответ 201
2026-11-30T09:51:36.247993Z  secrets-access        list secrets от system:serviceaccount:secure-ops:monitoring, ответ 403
2026-11-30T09:51:36.247993Z  impersonation         minikube-user действует от имени system:serviceaccount:secure-ops:monitoring: list secrets, ответ 403
2026-11-30T09:51:36.247993Z  forbidden             отказ: system:serviceaccount:secure-ops:monitoring list secrets/ в kube-system
2026-11-30T09:51:36.383225Z  privileged-pod        создан под с privileged: true (контейнеры ['pwn']), ответ 201
2026-11-30T09:51:36.598982Z  pod-exec              exec в под kube-system/coredns-559f6c778d-wmnwv от minikube-user, ответ 101
2026-11-30T09:51:36.788638Z  rbac-escalation       create rolebindings secure-ops/escalate-binding на роль неизвестна (roleRef не записан, уровень Metadata) от minikube-user, ответ 201
```

## Что фильтрует скрипт

| Категория | Условие |
| --- | --- |
| `secrets-access` | `get/list/watch secrets` от не системного субъекта: сервисный аккаунт, impersonation или отказ 403 |
| `privileged-pod` | `create pods`, где у контейнера `securityContext.privileged: true` |
| `pod-exec` | подресурс `pods/exec` или `pods/attach` |
| `rbac-escalation` | `create/update/patch` RoleBinding и ClusterRoleBinding на роли `cluster-admin`, `admin`, `edit`, любые ClusterRoleBinding и привязки без записанного `roleRef` |
| `audit-policy-tamper` | обращения к объектам и путям с `audit` в имени |
| `impersonation` | запросы с `impersonatedUser` |
| `forbidden` | отказы 403 не системным субъектам |

Штатные действия компонентов кластера (`system:kube-controller-manager`, `system:node:*`, сервисные аккаунты
`kube-system`, учётные записи инициализации kubeadm и аддонов Minikube) исключены.

Проверки из задания на том же журнале:

```shell
jq 'select(.objectRef.resource=="secrets" and .verb=="get")' audit.log
jq 'select(.verb=="create" and .objectRef.subresource=="exec")' audit.log
jq 'select(.objectRef.resource=="pods" and .requestObject.spec.containers[].securityContext.privileged==true)' audit.log
grep -i 'audit-policy' audit.log
```

Первая проверка ищет только `get`, а симуляция из-за отсутствия токенов `default-token-*` делает `list`, поэтому
`filter-audit.py` учитывает оба глагола. Последняя проверка находит только аргумент `--audit-policy-file` в описании
пода kube-apiserver: попытка удаления до API не дошла (см. `analysis.md`, п. 5).
