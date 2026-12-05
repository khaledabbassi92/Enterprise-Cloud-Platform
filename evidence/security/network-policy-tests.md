# Network Policy Verification

Run: 2026-12-05 19:18:52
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
| Allow: gateway -> API | allow | unknown | ERROR | kubectl exec failed (exit 1): error: Internal error occurred: Internal error occurred: error executing command in container: failed to exec in container: failed to start exec "2807037ce241db72b8183d9200ab4229defe6a780b8a8f1b4deed48b10ef20a6": OCI runtime exec failed: exec failed: unable to start container process: exec: "python3": executable file not found in $PATH |
| Allow: API -> PostgreSQL | allow | unknown | ERROR | kubectl exec failed (exit 1): File "<string>", line 1
    import socket; s=socket.socket(); s.settimeout(3); r=s.connect_ex((bytes.fromhex(706F7374677265732E706C6174666F726D2E7376632E636C75737465722E6C6F63616C).decode(), 5432)); print(RESULT= + (allow if r == 0 else deny) + 
                                                                                       ^
SyntaxError: invalid decimal literal
command terminated with exit code 1 |
| Allow: API -> Redis | allow | unknown | ERROR | kubectl exec failed (exit 1): File "<string>", line 1
    import socket; s=socket.socket(); s.settimeout(3); r=s.connect_ex((bytes.fromhex(72656469732E706C6174666F726D2E7376632E636C75737465722E6C6F63616C).decode(), 6379)); print(RESULT= + (allow if r == 0 else deny) + 
                                                                                                   ^
SyntaxError: invalid decimal literal
command terminated with exit code 1 |
| Allow: API -> OpenBao | allow | unknown | ERROR | kubectl exec failed (exit 1): File "<string>", line 1
    import socket; s=socket.socket(); s.settimeout(3); r=s.connect_ex((bytes.fromhex(6F70656E62616F2E736563726574732E7376632E636C75737465722E6C6F63616C).decode(), 8200)); print(RESULT= + (allow if r == 0 else deny) + 
                                                                                     ^
SyntaxError: invalid decimal literal
command terminated with exit code 1 |
