# Задание 5. Управление трафиком внутри кластера Kubernetes

Файлы:

- `non-admin-api-allow.yaml` — сетевые политики (результат задания);
- `check-traffic.sh` — проверка: обращается из каждого пода ко всем сервисам и сравнивает с ожиданием.

## Политики

| Политика | К каким подам | Откуда разрешён входящий трафик |
| --- | --- | --- |
| `default-deny-ingress` | все поды namespace `default` | ниоткуда (запрет по умолчанию) |
| `allow-front-end-to-back-end-api` | `role=back-end-api` | `role=front-end` |
| `allow-back-end-api-to-front-end` | `role=front-end` | `role=back-end-api` |
| `allow-admin-front-end-to-admin-back-end-api` | `role=admin-back-end-api` | `role=admin-front-end` |
| `allow-admin-back-end-api-to-admin-front-end` | `role=admin-front-end` | `role=admin-back-end-api` |

Итог: трафик разрешён в обе стороны только внутри пар `front-end` ↔ `back-end-api` и `admin-front-end` ↔
`admin-back-end-api`. Пользовательский интерфейс не достаёт до админского API и наоборот; посторонние поды не достают
ни до одного сервиса.

## Как запустить

1. Кластер с сетевым плагином, который применяет NetworkPolicy. Встроенная сеть Minikube политики не применяет,
   поэтому нужен Calico:

```shell
minikube start --cni=calico
kubectl -n kube-system wait --for=condition=Ready pod -l k8s-app=calico-node --timeout=240s
```

2. Четыре сервиса с метками-ролями:

```shell
kubectl run front-end-app --image=nginx --labels role=front-end --expose --port 80
kubectl run back-end-api-app --image=nginx --labels role=back-end-api --expose --port 80
kubectl run admin-front-end-app --image=nginx --labels role=admin-front-end --expose --port 80
kubectl run admin-back-end-api-app --image=nginx --labels role=admin-back-end-api --expose --port 80
```

3. Сетевые политики:

```shell
kubectl apply -f non-admin-api-allow.yaml
```

4. Проверка:

```shell
bash check-traffic.sh
```

Под без метки, как в команде из задания, не получает ответа:

```shell
kubectl run test-$RANDOM --rm -i -t --image=alpine -- sh
/ # wget -qO- --timeout=2 http://back-end-api-app
wget: download timed out
```

**Почему проверка идёт из подов приложений.** Сервис, созданный `kubectl run --expose`, выбирает поды по метке `role`.
Тестовый под с той же меткой сам попадёт в эндпоинты сервиса, и часть запросов уйдёт на него. Поэтому разрешённые пары
проверяются из подов приложений: в образе nginx есть `curl`.

## Результат проверки (Minikube 1.39, Kubernetes 1.37, Calico)

```
клиент \ сервис         front-end-app    back-end-api-app   admin-front-end-app   admin-back-end-api-app
front-end-app           -                ok                 deny                  deny
back-end-api-app        ok               -                  deny                  deny
admin-front-end-app     deny             deny               -                     ok
admin-back-end-api-app  deny             deny               ok                    -
test-no-label           deny             deny               deny                  deny
Результат совпадает с ожидаемым
```
