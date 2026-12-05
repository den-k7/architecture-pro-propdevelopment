#!/usr/bin/env python3
"""Фильтрация Kubernetes audit.log: выделяет подозрительные события и сохраняет выжимку в JSON.

Использование: python3 filter-audit.py [audit.log] [audit-extract.json]
"""
import json
import sys
from collections import Counter

SRC = sys.argv[1] if len(sys.argv) > 1 else "audit.log"
DST = sys.argv[2] if len(sys.argv) > 2 else "audit-extract.json"

# служебные учётные записи компонентов кластера — их штатная работа с секретами не интересна
SYSTEM_USERS = ("system:kube-controller-manager", "system:kube-scheduler", "system:apiserver",
                "system:kube-proxy", "system:node:", "system:serviceaccount:kube-system:")
# учётные записи штатной инициализации кластера (kubeadm и аддоны minikube)
BOOTSTRAP_USERS = {"kubernetes-admin", "kubernetes-super-admin", "minikube"}
PRIVILEGED_ROLES = {"cluster-admin", "admin", "edit"}


def is_system(user):
    return user.startswith(SYSTEM_USERS) or user in BOOTSTRAP_USERS


def containers(ev):
    spec = (ev.get("requestObject") or {}).get("spec") or {}
    return spec.get("containers", []) + spec.get("initContainers", []) + spec.get("ephemeralContainers", [])


def classify(ev):
    """Возвращает список (категория, причина) для события."""
    hits = []
    ref = ev.get("objectRef") or {}
    res, sub, verb = ref.get("resource"), ref.get("subresource"), ev.get("verb")
    user = (ev.get("user") or {}).get("username", "")
    imp = (ev.get("impersonatedUser") or {}).get("username")
    code = (ev.get("responseStatus") or {}).get("code")
    uri = ev.get("requestURI", "")

    if res == "secrets" and verb in ("get", "list", "watch") and not is_system(user):
        actor = imp or user
        if actor.startswith("system:serviceaccount:") or imp or code == 403:
            hits.append(("secrets-access", f"{verb} secrets от {actor}, ответ {code}"))

    if res == "pods" and verb == "create" and not sub and not is_system(user):
        priv = [c.get("name") for c in containers(ev) if (c.get("securityContext") or {}).get("privileged")]
        if priv:
            hits.append(("privileged-pod", f"создан под с privileged: true (контейнеры {priv}), ответ {code}"))

    if res == "pods" and sub in ("exec", "attach") :
        hits.append(("pod-exec", f"{sub} в под {ref.get('namespace')}/{ref.get('name')} от {imp or user}, ответ {code}"))

    if res in ("rolebindings", "clusterrolebindings") and verb in ("create", "update", "patch") \
            and not is_system(user):
        # roleRef виден только при уровне RequestResponse; в политике из задания rolebindings указаны в группе ""
        # вместо rbac.authorization.k8s.io и пишутся на уровне Metadata — тогда роль неизвестна, событие всё равно отмечаем
        role = ((ev.get("requestObject") or {}).get("roleRef") or {}).get("name")
        role_txt = role or "неизвестна (roleRef не записан, уровень Metadata)"
        if role is None or role in PRIVILEGED_ROLES or res == "clusterrolebindings":
            hits.append(("rbac-escalation", f"{verb} {res} {ref.get('namespace') or ''}/{ref.get('name')} "
                                            f"на роль {role_txt} от {imp or user}, ответ {code}"))

    if "audit" in uri.lower() and "audit" in (ref.get("name") or uri).lower():
        hits.append(("audit-policy-tamper", f"{verb} {uri} от {imp or user}, ответ {code}"))

    if imp and not is_system(user):
        hits.append(("impersonation", f"{user} действует от имени {imp}: {verb} {res}, ответ {code}"))

    if code == 403 and not is_system(user):
        hits.append(("forbidden", f"отказ: {imp or user} {verb} {res}/{sub or ''} в {ref.get('namespace')}"))
    return hits


def compact(ev):
    """Оставляет поля, нужные для расследования; requestObject — только для подов и привязок ролей."""
    ref = ev.get("objectRef") or {}
    out = {
        "timestamp": ev.get("requestReceivedTimestamp"),
        "auditID": ev.get("auditID"),
        "user": (ev.get("user") or {}).get("username"),
        "groups": (ev.get("user") or {}).get("groups"),
        "impersonatedUser": (ev.get("impersonatedUser") or {}).get("username"),
        "sourceIPs": ev.get("sourceIPs"),
        "userAgent": ev.get("userAgent"),
        "verb": ev.get("verb"),
        "resource": ref.get("resource"),
        "subresource": ref.get("subresource"),
        "namespace": ref.get("namespace"),
        "name": ref.get("name"),
        "requestURI": ev.get("requestURI"),
        "responseCode": (ev.get("responseStatus") or {}).get("code"),
        "responseReason": (ev.get("responseStatus") or {}).get("reason"),
        "authorization": {k: v for k, v in (ev.get("annotations") or {}).items() if k.startswith("authorization")},
    }
    req = ev.get("requestObject") or {}
    if ref.get("resource") == "pods" and req.get("spec"):
        out["requestObject"] = {"containers": [{"name": c.get("name"), "image": c.get("image"),
                                                "securityContext": c.get("securityContext")} for c in containers(ev)]}
    if ref.get("resource") in ("rolebindings", "clusterrolebindings") and req:
        out["requestObject"] = {"roleRef": req.get("roleRef"), "subjects": req.get("subjects")}
    if ref.get("subresource") == "exec":
        out["command"] = [p.split("=", 1)[1] for p in (ev.get("requestURI") or "").split("?", 1)[-1].split("&")
                          if p.startswith("command=")]
    return out


def main():
    events, extract = 0, []
    with open(SRC, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line.startswith("{"):
                continue
            ev = json.loads(line)
            if ev.get("stage") != "ResponseComplete":
                continue
            events += 1
            hits = classify(ev)
            if hits:
                item = compact(ev)
                item["findings"] = [{"category": c, "reason": r} for c, r in hits]
                extract.append(item)

    with open(DST, "w", encoding="utf-8") as fh:
        json.dump(extract, fh, ensure_ascii=False, indent=2)

    print(f"Событий ResponseComplete: {events}, подозрительных: {len(extract)} -> {DST}\n")
    for cat, n in sorted(Counter(f["category"] for e in extract for f in e["findings"]).items()):
        print(f"  {cat:22} {n}")
    print()
    for e in extract:
        for f in e["findings"]:
            print(f"{e['timestamp']}  {f['category']:20}  {f['reason']}")


if __name__ == "__main__":
    main()
