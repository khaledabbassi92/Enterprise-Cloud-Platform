"""Offline NetworkPolicy evaluator driven by security/network-matrix.json."""
from __future__ import annotations

import json
import sys
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
POLICY_FILE = REPO_ROOT / "security/networkpolicies.yaml"
MATRIX_FILE = REPO_ROOT / "security/network-matrix.json"

with POLICY_FILE.open(encoding="utf-8") as f:
    policies = [p for p in yaml.safe_load_all(f) if p]

with MATRIX_FILE.open(encoding="utf-8") as f:
    matrix = json.load(f)

NS_LABELS = matrix["namespaces"]
PODS = {
    name: (entry["namespace"], entry["labels"])
    for name, entry in matrix["pods"].items()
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
        return pod_ns == policy_ns and (
            pod_selector is None or matches(pod_selector, pod_labels)
        )
    if not matches(ns_selector, NS_LABELS[pod_ns]):
        return False
    return pod_selector is None or matches(pod_selector, pod_labels)


def port_matches(rule, protocol, port):
    ports = rule.get("ports")
    if not ports:
        return True
    return any(
        p.get("protocol", "TCP") == protocol and p.get("port") == port
        for p in ports
    )


def direction_allowed(direction, namespace, labels, peer_ns, peer_labels, protocol, port):
    applicable = [
        p for p in policies
        if selected(p, namespace, labels)
        and direction.capitalize() in p["spec"].get("policyTypes", [])
    ]
    if not applicable:
        return True
    key = "ingress" if direction == "ingress" else "egress"
    peer_key = "from" if direction == "ingress" else "to"
    for policy in applicable:
        for rule in policy["spec"].get(key, []):
            peers = rule.get(peer_key)
            matched = peers is None or any(
                peer_matches(policy["metadata"]["namespace"], peer, peer_ns, peer_labels)
                for peer in peers
            )
            if matched and port_matches(rule, protocol, port):
                return True
    return False


def flow(source, destination, port, protocol="TCP"):
    src_ns, src_labels = PODS[source]
    dst_ns, dst_labels = PODS[destination]
    return (
        direction_allowed("egress", src_ns, src_labels, dst_ns, dst_labels, protocol, port)
        and direction_allowed("ingress", dst_ns, dst_labels, src_ns, src_labels, protocol, port)
    )


def main() -> int:
    failures = 0
    flows = matrix["flows"]
    print("\n========== NETWORK POLICY MODEL ==========\n")
    for case in flows:
        expected = case["expect"].lower() == "allow"
        actual = flow(case["source"], case["destination"], case["port"], case.get("protocol", "TCP"))
        passed = actual == expected
        failures += int(not passed)
        print(
            f"{'PASS' if passed else 'FAIL'} "
            f"{case['name']:38} "
            f"expected={'ALLOW' if expected else 'DENY':5} "
            f"actual={'ALLOW' if actual else 'DENY'}"
        )
    print(f"\nTotal: {len(flows)}")
    print(f"Failures: {failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
