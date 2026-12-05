
"""Offline NetworkPolicy evaluator for Enterprise Cloud Platform."""

import sys

import yaml

with open("security/networkpolicies.yaml", encoding="utf-8") as f:
    policies = [p for p in yaml.safe_load_all(f) if p]

NS_LABELS = {
    "platform": {"kubernetes.io/metadata.name": "platform"},
    "secrets": {"kubernetes.io/metadata.name": "secrets"},
    "default": {"kubernetes.io/metadata.name": "default"},
    "kube-system": {"kubernetes.io/metadata.name": "kube-system"},
}

PODS = {
    "gateway": ("platform", {"app": "platform-gateway"}),
    "api": ("platform", {"app": "platform-api"}),
    "postgres": ("platform", {"app": "postgres"}),
    "redis": ("platform", {"app": "redis"}),
    "platform-test": ("platform", {"run": "np-test-platform"}),
    "openbao": ("secrets", {"app": "openbao"}),
    "default-test": ("default", {"run": "np-test-default"}),
    "coredns": ("kube-system", {"k8s-app": "kube-dns"}),
}


def matches(selector, labels):
    return all(
        labels.get(k) == v
        for k, v in selector.get("matchLabels", {}).items()
    )


def selected(policy, namespace, labels):
    return (
        policy["metadata"]["namespace"] == namespace
        and matches(policy["spec"]["podSelector"], labels)
    )


def peer_matches(policy_ns, peer, pod_ns, pod_labels):
    ns_selector = peer.get("namespaceSelector")
    pod_selector = peer.get("podSelector")

    if ns_selector is None:
        return (
            pod_ns == policy_ns
            and (
                pod_selector is None
                or matches(pod_selector, pod_labels)
            )
        )

    if not matches(ns_selector, NS_LABELS[pod_ns]):
        return False

    return (
        pod_selector is None
        or matches(pod_selector, pod_labels)
    )


def port_matches(rule, protocol, port):
    ports = rule.get("ports")
    if not ports:
        return True

    return any(
        p.get("protocol", "TCP") == protocol
        and p.get("port") == port
        for p in ports
    )


def direction_allowed(
    direction, namespace, labels,
    peer_ns, peer_labels, protocol, port
):
    applicable = [
        p for p in policies
        if selected(p, namespace, labels)
        and direction.capitalize()
        in p["spec"].get("policyTypes", [])
    ]

    if not applicable:
        return True

    key = "ingress" if direction == "ingress" else "egress"
    peer_key = "from" if direction == "ingress" else "to"

    for policy in applicable:
        for rule in policy["spec"].get(key, []):
            peers = rule.get(peer_key)

            matched = (
                peers is None
                or any(
                    peer_matches(
                        policy["metadata"]["namespace"],
                        peer,
                        peer_ns,
                        peer_labels
                    )
                    for peer in peers
                )
            )

            if matched and port_matches(rule, protocol, port):
                return True

    return False


def flow(source, destination, port, protocol="TCP"):
    src_ns, src_labels = PODS[source]
    dst_ns, dst_labels = PODS[destination]

    return (
        direction_allowed(
            "egress", src_ns, src_labels,
            dst_ns, dst_labels, protocol, port
        )
        and direction_allowed(
            "ingress", dst_ns, dst_labels,
            src_ns, src_labels, protocol, port
        )
    )


CASES = [
    ("gateway -> API", "gateway", "api", 8000, "TCP", True),
    ("API -> PostgreSQL", "api", "postgres", 5432, "TCP", True),
    ("API -> Redis", "api", "redis", 6379, "TCP", True),
    ("API -> OpenBao", "api", "openbao", 8200, "TCP", True),
    ("API -> DNS", "api", "coredns", 53, "UDP", True),
    ("Gateway -> DNS", "gateway", "coredns", 53, "UDP", True),
    ("PostgreSQL -> DNS", "postgres", "coredns", 53, "UDP", True),
    ("Untrusted platform -> API", "platform-test", "api", 8000, "TCP", False),
    ("Untrusted platform -> PostgreSQL", "platform-test", "postgres", 5432, "TCP", False),
    ("Untrusted platform -> Redis", "platform-test", "redis", 6379, "TCP", False),
    ("Untrusted platform -> OpenBao", "platform-test", "openbao", 8200, "TCP", False),
    ("Default -> API", "default-test", "api", 8000, "TCP", False),
    ("Default -> PostgreSQL", "default-test", "postgres", 5432, "TCP", False),
    ("Default -> Redis", "default-test", "redis", 6379, "TCP", False),
    ("Default -> OpenBao", "default-test", "openbao", 8200, "TCP", False),
    ("Gateway -> PostgreSQL", "gateway", "postgres", 5432, "TCP", False),
    ("PostgreSQL -> API", "postgres", "api", 8000, "TCP", False),
    ("API -> Gateway", "api", "gateway", 8443, "TCP", False),
    ("Untrusted platform -> gateway", "platform-test", "gateway", 8443, "TCP", False),
]

failures = 0

print("\n========== NETWORK POLICY MODEL ==========\n")

for name, src, dst, port, protocol, expected in CASES:
    actual = flow(src, dst, port, protocol)
    passed = actual == expected
    failures += not passed

    print(
        f"{'PASS' if passed else 'FAIL'} "
        f"{name:38} "
        f"expected={'ALLOW' if expected else 'DENY':5} "
        f"actual={'ALLOW' if actual else 'DENY'}"
    )

print(f"\nTotal: {len(CASES)}")
print(f"Failures: {failures}")

sys.exit(1 if failures else 0)
