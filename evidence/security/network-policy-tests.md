# Network Policy Verification

Run: 2026-12-05 19:23:12
Probe image: nicolaka/netshoot:latest

Summary: 32 PASS, 0 FAIL, 0 INCONCLUSIVE/ERROR

| Test | Expected | Actual | Result | Detail |
|------|----------|--------|--------|--------|
| Policy exists: platform/platform-default-deny | present | present | PASS |  |
| Policy exists: platform/platform-allow-dns | present | present | PASS |  |
| Policy exists: platform/gateway-ingress | present | present | PASS |  |
| Policy exists: platform/gateway-to-api | present | present | PASS |  |
| Policy exists: platform/api-from-gateway | present | present | PASS |  |
| Policy exists: platform/api-to-data-services | present | present | PASS |  |
| Policy exists: platform/postgres-from-api | present | present | PASS |  |
| Policy exists: platform/redis-from-api | present | present | PASS |  |
| Policy exists: secrets/secrets-default-deny | present | present | PASS |  |
| Policy exists: secrets/secrets-allow-dns | present | present | PASS |  |
| Policy exists: secrets/openbao-from-api | present | present | PASS |  |
| Ready: platform-api | ready | ready | PASS |  |
| Ready: platform-gateway | ready | ready | PASS |  |
| Ready: postgres | ready | ready | PASS |  |
| Ready: redis | ready | ready | PASS |  |
| Ready: openbao | ready | ready | PASS |  |
| Probe creation: platform/np-test-gateway | running | running | PASS | Readiness intentionally disabled. |
| Probe creation: platform/np-test-api | running | running | PASS | Readiness intentionally disabled. |
| Probe creation: default/np-test-default | running | running | PASS | Readiness intentionally disabled. |
| Probe creation: secrets/np-test-secrets | running | running | PASS | Readiness intentionally disabled. |
| DNS: platform API probe -> platform-api | resolve | resolved | PASS | platform-api.platform.svc.cluster.local |
| DNS: platform API probe -> postgres | resolve | resolved | PASS | postgres.platform.svc.cluster.local |
| DNS: secrets probe -> openbao | resolve | resolved | PASS | openbao.secrets.svc.cluster.local |
| Allow: gateway -> API | allow | allow | PASS | nc exit=0; Connection to platform-api.platform.svc.cluster.local (10.96.26.115) 8000 port [tcp/*] succeeded! |
| Allow: API -> PostgreSQL | allow | allow | PASS | nc exit=0; Connection to postgres.platform.svc.cluster.local (192.168.64.110) 5432 port [tcp/postgresql] succeeded! |
| Allow: API -> Redis | allow | allow | PASS | nc exit=0; Connection to redis.platform.svc.cluster.local (10.96.248.181) 6379 port [tcp/redis] succeeded! |
| Allow: API -> OpenBao | allow | allow | PASS | nc exit=0; Connection to openbao.secrets.svc.cluster.local (10.96.151.113) 8200 port [tcp/*] succeeded! |
| Deny: default -> PostgreSQL | deny | deny | PASS | nc exit=1; nc: connect to postgres.platform.svc.cluster.local (192.168.64.110) port 5432 (tcp) timed out: Operation in progress command terminated with exit code 1 |
| Deny: default -> Redis | deny | deny | PASS | nc exit=1; nc: connect to redis.platform.svc.cluster.local (10.96.248.181) port 6379 (tcp) timed out: Operation in progress command terminated with exit code 1 |
| Deny: default -> OpenBao | deny | deny | PASS | nc exit=1; nc: connect to openbao.secrets.svc.cluster.local (10.96.151.113) port 8200 (tcp) timed out: Operation in progress command terminated with exit code 1 |
| Deny: default -> API | deny | deny | PASS | nc exit=1; nc: connect to platform-api.platform.svc.cluster.local (10.96.26.115) port 8000 (tcp) timed out: Operation in progress command terminated with exit code 1 |
| Deny: secrets -> PostgreSQL | deny | deny | PASS | nc exit=1; nc: connect to postgres.platform.svc.cluster.local (192.168.64.110) port 5432 (tcp) timed out: Operation in progress command terminated with exit code 1 |
