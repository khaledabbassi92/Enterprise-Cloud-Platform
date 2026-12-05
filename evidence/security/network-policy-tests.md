# Network Policy Verification

Run: 2026-12-05 16:38:11
Probe image: nicolaka/netshoot:latest

Summary: 16 PASS, 0 FAIL, 4 INCONCLUSIVE/ERROR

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
| Allow: gateway -> API | allow | unknown | ERROR | exec failed (exit 2): RC=$?
elif command -v python3 >/dev/null 2>&1; then python3 -c import: line 0: syntax error: unexpected end of file (expecting "fi")
command terminated with exit code 2 |
| Allow: API -> PostgreSQL | allow | unknown | ERROR | exec failed (exit 2): RC=$?
elif command -v python3 >/dev/null 2>&1; then python3 -c import: 1: Syntax error: end of file unexpected (expecting "fi")
command terminated with exit code 2 |
| Allow: API -> Redis | allow | unknown | ERROR | exec failed (exit 2): RC=$?
elif command -v python3 >/dev/null 2>&1; then python3 -c import: 1: Syntax error: end of file unexpected (expecting "fi")
command terminated with exit code 2 |
| Allow: API -> OpenBao | allow | unknown | ERROR | exec failed (exit 2): RC=$?
elif command -v python3 >/dev/null 2>&1; then python3 -c import: 1: Syntax error: end of file unexpected (expecting "fi")
command terminated with exit code 2 |
