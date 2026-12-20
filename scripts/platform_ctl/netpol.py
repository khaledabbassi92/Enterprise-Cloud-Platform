"""Native Python live NetworkPolicy verifier driven by security/network-matrix.json."""
from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .config import PlatformConfig, validate_network_matrix
from .runner import PlatformError, kubectl, retry_until

logger = logging.getLogger("platform_ctl.netpol")

DEFAULT_PROBE_IMAGE = "nicolaka/netshoot:latest"

REQUIRED_POLICIES = (
    ("platform", "platform-default-deny"),
    ("platform", "platform-allow-dns"),
    ("platform", "gateway-ingress"),
    ("platform", "gateway-to-api"),
    ("platform", "api-from-gateway"),
    ("platform", "api-to-data-services"),
    ("platform", "postgres-from-api"),
    ("platform", "redis-from-api"),
    ("secrets", "secrets-default-deny"),
    ("secrets", "secrets-allow-dns"),
    ("secrets", "openbao-from-api"),
)

SERVICE_TARGETS = {
    "api": "platform-api.platform.svc.cluster.local",
    "gateway": "platform-gateway.platform.svc.cluster.local",
    "postgres": "postgres.platform.svc.cluster.local",
    "redis": "redis.platform.svc.cluster.local",
    "openbao": "openbao.secrets.svc.cluster.local",
}

PROBE_POD_MAP = {
    "gateway": ("platform", "np-test-gateway", {"app": "platform-gateway"}),
    "api": ("platform", "np-test-api", {"app": "platform-api"}),
    "platform-test": ("platform", "np-test-platform", {"run": "np-test-platform"}),
    "default-test": ("default", "np-test-default", {"run": "np-test-default"}),
}

_TIMEOUT_RE = re.compile(r"timed out|operation timed out|i/o timeout", re.IGNORECASE)
_REFUSED_RE = re.compile(r"connection refused|actively refused", re.IGNORECASE)
_DNS_OK_RE = re.compile(r"Address:\s*\d", re.IGNORECASE | re.MULTILINE)


@dataclass(frozen=True)
class ProbeResult:
    test: str
    expected: str
    actual: str
    result: str
    detail: str = ""


def _sanitize_cell(text: str) -> str:
    return re.sub(r"[\r\n|\s]+", " ", text).strip()


def classify_tcp_result(returncode: int, output: str) -> tuple[str, str]:
    """Classify netcat exit code and verbose output as allow/deny/reject/unknown."""
    if returncode == 0:
        return "allow", ""
    if _TIMEOUT_RE.search(output):
        return "deny", ""
    if _REFUSED_RE.search(output):
        return "reject", ""
    return "unknown", output


def build_ephemeral_probe_pod(
    namespace: str,
    name: str,
    labels: dict[str, str],
    probe_image: str = DEFAULT_PROBE_IMAGE,
) -> dict[str, Any]:
    """Build an ephemeral non-root netshoot pod spec (readiness forced false)."""
    merged_labels = {
        "network-policy-test": "true",
        "app.kubernetes.io/managed-by": "network-policy-verifier",
        **labels,
    }
    return {
        "apiVersion": "v1",
        "kind": "Pod",
        "metadata": {"name": name, "namespace": namespace, "labels": merged_labels},
        "spec": {
            "restartPolicy": "Never",
            "automountServiceAccountToken": False,
            "securityContext": {
                "runAsNonRoot": True,
                "runAsUser": 1000,
                "runAsGroup": 1000,
                "seccompProfile": {"type": "RuntimeDefault"},
            },
            "containers": [
                {
                    "name": "probe",
                    "image": probe_image,
                    "imagePullPolicy": "IfNotPresent",
                    "command": ["sh", "-c", "sleep 3600"],
                    "readinessProbe": {
                        "exec": {"command": ["sh", "-c", "exit 1"]},
                        "initialDelaySeconds": 1,
                        "periodSeconds": 5,
                        "failureThreshold": 1,
                    },
                    "securityContext": {
                        "allowPrivilegeEscalation": False,
                        "capabilities": {"drop": ["ALL"]},
                    },
                    "resources": {
                        "requests": {"cpu": "10m", "memory": "16Mi"},
                        "limits": {"cpu": "100m", "memory": "128Mi"},
                    },
                }
            ],
        },
    }


def write_evidence_report(
    evidence_path: Path,
    results: list[ProbeResult],
    *,
    probe_image: str = DEFAULT_PROBE_IMAGE,
) -> None:
    """Write a sanitized Markdown NetworkPolicy verification evidence report."""
    passed = sum(1 for r in results if r.result == "PASS")
    failed = sum(1 for r in results if r.result == "FAIL")
    other = sum(1 for r in results if r.result in ("ERROR", "INCONCLUSIVE"))
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")

    lines = [
        "# Network Policy Verification",
        "",
        f"Run: {stamp}",
        f"Probe image: {probe_image}",
        "",
        f"Summary: {passed} PASS, {failed} FAIL, {other} INCONCLUSIVE/ERROR",
        "",
        "| Test | Expected | Actual | Result | Detail |",
        "|------|----------|--------|--------|--------|",
    ]
    for r in results:
        lines.append(
            f"| {_sanitize_cell(r.test)} | {r.expected} | {r.actual} | {r.result} | {_sanitize_cell(r.detail)} |"
        )
    evidence_path.parent.mkdir(parents=True, exist_ok=True)
    evidence_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def _create_probe_pod(
    cfg: PlatformConfig,
    namespace: str,
    name: str,
    labels: dict[str, str],
    probe_image: str,
    wait_seconds: int,
) -> tuple[bool, str]:
    kubectl(
        "delete", "pod", name, "-n", namespace,
        "--ignore-not-found=true", "--wait=true", "--timeout=30s",
        context=cfg.context, check=False,
    )
    spec = build_ephemeral_probe_pod(namespace, name, labels, probe_image)
    apply_res = kubectl(
        "apply", "-f", "-",
        context=cfg.context,
        input_text=json.dumps(spec),
        check=False,
    )
    if apply_res.returncode != 0:
        return False, apply_res.combined_output

    def _is_running() -> bool:
        res = kubectl(
            "get", "pod", name, "-n", namespace, "-o", "jsonpath={.status.phase}",
            context=cfg.context, check=False,
        )
        return res.returncode == 0 and res.stdout.strip() == "Running"

    try:
        retry_until(
            _is_running,
            attempts=max(1, wait_seconds // 2),
            delay_seconds=2.0,
            description=f"probe pod {namespace}/{name} Running",
        )
        return True, ""
    except PlatformError as exc:
        return False, str(exc)


def _remove_probe_pod(cfg: PlatformConfig, namespace: str, name: str) -> None:
    kubectl(
        "delete", "pod", name, "-n", namespace,
        "--ignore-not-found=true", "--wait=false",
        context=cfg.context, check=False,
    )


def verify_network_policies(
    cfg: PlatformConfig,
    *,
    probe_image: str = DEFAULT_PROBE_IMAGE,
    wait_seconds: int = 120,
    evidence_dir: Path | None = None,
) -> list[ProbeResult]:
    """Run live NetworkPolicy checks driven by security/network-matrix.json."""
    matrix = validate_network_matrix(cfg.network_matrix_file)
    results: list[ProbeResult] = []
    ready_probes: dict[str, tuple[str, str]] = {}

    def record(test: str, expected: str, actual: str, result: str, detail: str = "") -> None:
        results.append(ProbeResult(test, expected, actual, result, detail))
        logger.info("[%s] %s: expected=%s actual=%s", result, test, expected, actual)

    # 1. Verify required NetworkPolicy objects exist.
    for ns, policy_name in REQUIRED_POLICIES:
        res = kubectl(
            "get", "networkpolicy", policy_name, "-n", ns, "--ignore-not-found", "-o", "name",
            context=cfg.context, check=False,
        )
        present = res.returncode == 0 and bool(res.stdout.strip())
        record(
            f"Policy exists: {ns}/{policy_name}",
            "present",
            "present" if present else "missing",
            "PASS" if present else "FAIL",
        )

    try:
        # 2. Create ephemeral probe pods matching matrix roles.
        for role, (ns, pod_name, labels) in PROBE_POD_MAP.items():
            ok, detail = _create_probe_pod(cfg, ns, pod_name, labels, probe_image, wait_seconds)
            record(
                f"Probe creation: {ns}/{pod_name}",
                "running",
                "running" if ok else "failed",
                "PASS" if ok else "ERROR",
                detail or "Readiness intentionally disabled.",
            )
            if ok:
                ready_probes[role] = (ns, pod_name)

        # 3. Verify core DNS resolution from API probe.
        if "api" in ready_probes:
            api_ns, api_pod = ready_probes["api"]
            for target_key in ("api", "postgres", "redis", "openbao"):
                host = SERVICE_TARGETS[target_key]
                res = kubectl("exec", "-n", api_ns, f"pod/{api_pod}", "--", "nslookup", host, context=cfg.context, check=False)
                resolved = res.returncode == 0 and bool(_DNS_OK_RE.search(res.stdout + "\n" + res.stderr))
                record(
                    f"DNS: api -> {target_key}",
                    "resolve",
                    "resolved" if resolved else "not-resolved",
                    "PASS" if resolved else "FAIL",
                    host if resolved else f"exit={res.returncode}; {res.combined_output}",
                )

        # 4. Execute TCP flows from security/network-matrix.json.
        for flow in matrix["flows"]:
            if flow.get("protocol", "TCP").upper() != "TCP":
                continue
            src = flow["source"]
            dst = flow["destination"]
            if src not in ready_probes or dst not in SERVICE_TARGETS:
                continue
            src_ns, src_pod = ready_probes[src]
            target_host = SERVICE_TARGETS[dst]
            port = int(flow["port"])
            expected = str(flow["expect"]).lower()

            res = kubectl(
                "exec", "-n", src_ns, f"pod/{src_pod}", "--",
                "nc", "-z", "-v", "-w", "4", target_host, str(port),
                context=cfg.context, check=False,
            )
            actual, _ = classify_tcp_result(res.returncode, res.combined_output)
            if actual == "unknown":
                record(flow["name"], expected, "unknown", "ERROR", f"exit={res.returncode}; {res.combined_output}")
            else:
                status = "PASS" if actual == expected else "FAIL"
                record(flow["name"], expected, actual, status, f"nc exit={res.returncode}; {res.combined_output}")
    finally:
        for ns, pod_name, _ in PROBE_POD_MAP.values():
            _remove_probe_pod(cfg, ns, pod_name)

    target_dir = evidence_dir or (cfg.repo_root / "evidence/security")
    evidence_file = target_dir / "network-policy-tests.md"
    write_evidence_report(evidence_file, results, probe_image=probe_image)
    logger.info("Evidence written: %s", evidence_file)

    failures = sum(1 for r in results if r.result == "FAIL")
    errors = sum(1 for r in results if r.result in ("ERROR", "INCONCLUSIVE"))
    if failures > 0:
        raise PlatformError(f"NetworkPolicy verification failed ({failures} failing test(s)).")
    if errors > 0:
        raise PlatformError(f"NetworkPolicy verification incomplete ({errors} error/inconclusive test(s)).")
    return results
