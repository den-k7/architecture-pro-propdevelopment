# Задание 4. Ролевая модель доступа к Kubernetes

Доступ разграничен по оргструктуре PropDevelopment:

- **Платформенная зона** — администрирование, настройка и аудит кластера. Здесь работают DevOps-инженеры платформы,
  инженеры по эксплуатации и специалист по ИБ.
- **Доменная зона** — по namespace на каждый домен: `sales` (продажи), `housing` (ЖКУ), `finance` (финансы),
  `data` (дата). В свой namespace продуктовые команды домена получают права через RoleBinding; в чужие доступа нет.

Пользователи аутентифицируются клиентскими сертификатами: `CN` — имя пользователя, `O` — группа. Права выдаются
**группам**, а не отдельным пользователям: при переходе сотрудника в другую команду достаточно перевыпустить сертификат
с новой группой.

| Роль | Права роли | Группы пользователей |
| --- | --- | --- |
| `propdev-platform-admin` (ClusterRole + ClusterRoleBinding) | Полный доступ ко всем ресурсам кластера, включая RBAC, секреты и нересурсные URL. Привилегированная роль: состав группы минимальный и согласуется со специалистом по ИБ | `propdev:platform-admins` — DevOps-инженеры платформенной команды (2–3 человека, дежурные администраторы кластера) |
| `propdev-security-auditor` (ClusterRole + ClusterRoleBinding) | Только чтение (`get`, `list`, `watch`) всех ресурсов во всех namespace, **включая секреты**, RBAC (Role, ClusterRole, RoleBinding, ClusterRoleBinding), события, политики. Ничего не меняет. Привилегированная роль: просмотр секретов | `propdev:security` — специалист по ИБ (аудит конфигурации, расследование инцидентов) |
| `propdev-cluster-operator` (ClusterRole + ClusterRoleBinding) | **Настройка кластера.** Управление namespace, узлами (cordon, drain, метки), PersistentVolume, StorageClass, квотами и LimitRange, сетевыми политиками, IngressClass и Ingress, CRD, PriorityClass. Развёртывание рабочих нагрузок во всех namespace, чтение журналов подов. **Нет доступа** к секретам, к изменению RBAC и к `exec` в поды — нельзя повысить себе права и прочитать чужие данные | `propdev:cluster-operators` — инженеры по эксплуатации |
| `propdev-viewer` (ClusterRole + ClusterRoleBinding) | **Только просмотр** ресурсов кластера: поды, сервисы, деплойменты и другие рабочие нагрузки, ConfigMap, Ingress, сетевые политики, узлы, namespace, события, PVC. **Нет доступа** к секретам и журналам подов (в журналах могут быть ПДн), никаких изменений | `propdev:viewers` — владельцы продуктов, бизнес-аналитики, менеджеры операционных команд, которым нужно видеть состояние сервисов |
| `propdev-domain-developer` (ClusterRole, выдаётся RoleBinding в namespace домена) | В своём namespace: создание и изменение Deployment, StatefulSet, Job, CronJob, Service, ConfigMap, Ingress, HPA; просмотр и перезапуск подов, чтение журналов, просмотр событий. **Нет доступа** к секретам, `exec`, RBAC и чужим namespace | `propdev:sales-developers`, `propdev:housing-developers`, `propdev:finance-developers`, `propdev:data-developers` — разработчики продуктовых команд своего домена |
| `propdev-domain-devops` (ClusterRole, выдаётся RoleBinding в namespace домена) | Всё, что у `propdev-domain-developer`, плюс в своём namespace: управление секретами, ServiceAccount, PVC, сетевыми политиками; `exec` и `port-forward` в поды для диагностики. Привилегированная роль в пределах домена; RBAC и чужие namespace недоступны | `propdev:sales-devops`, `propdev:housing-devops`, `propdev:finance-devops`, `propdev:data-devops` — DevOps-инженеры продуктовых команд своего домена |

## Скрипты

Запускать по порядку на чистом Minikube (`minikube start`), из каталога `Task4`. Нужны `kubectl` и `openssl`.

| Скрипт | Что делает |
| --- | --- |
| `01-create-users.sh` | Создаёт 6 пользователей с сертификатами, подписанными CA кластера через Kubernetes CSR API. Добавляет их в kubeconfig как отдельные контексты; ключи и сертификаты кладёт в `./users/` |
| `02-create-roles.sh` | Создаёт namespace доменов (`sales`, `housing`, `finance`, `data`) и 6 ClusterRole из таблицы |
| `03-bind-roles.sh` | Привязывает роли к группам: ClusterRoleBinding — для платформенных ролей, RoleBinding в каждом namespace домена — для доменных. В конце проверяет права через `kubectl auth can-i` и под контекстами созданных пользователей |

Созданные пользователи:

| Пользователь | Группа | Ожидаемый доступ |
| --- | --- | --- |
| `anna-platform` | `propdev:platform-admins` | Всё |
| `ivan-security` | `propdev:security` | Чтение всего, включая секреты |
| `oleg-ops` | `propdev:cluster-operators` | Настройка кластера, без секретов и RBAC |
| `maria-analyst` | `propdev:viewers` | Только просмотр, без секретов |
| `petr-sales-dev` | `propdev:sales-developers` | Нагрузки в `sales`, без секретов |
| `nikita-sales-devops` | `propdev:sales-devops` | Нагрузки и секреты в `sales` |
