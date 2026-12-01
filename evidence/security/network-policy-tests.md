# NetworkPolicy enforcement tests

- Run at: 2026-12-01 12:53:23 +01:00
- CNI: Calico (calico-node present)
- Result: 6 of 14 checks FAILED.

| Test | Expected | Actual | Result |
|---|---|---|---|
| gateway -> api:8000 | allow | blocked/failed | FAIL |
| api -> postgres:5432 | allow | blocked/failed | FAIL |
| api -> redis:6379 | allow | blocked/failed | FAIL |
| api -> openbao:8200 | allow | blocked/failed | FAIL |
| unlabeled platform pod -> api:8000 | deny | blocked/failed | PASS |
| unlabeled platform pod -> postgres:5432 | deny | blocked/failed | PASS |
| unlabeled platform pod -> redis:6379 | deny | blocked/failed | PASS |
| unlabeled platform pod -> openbao:8200 | deny | blocked/failed | PASS |
| default-namespace pod -> api:8000 | deny | blocked/failed | PASS |
| default-namespace pod -> postgres:5432 | deny | blocked/failed | PASS |
| default-namespace pod -> redis:6379 | deny | blocked/failed | PASS |
| default-namespace pod -> openbao:8200 | deny | blocked/failed | PASS |
| host http://localhost:8080 redirects to HTTPS | 301 | 000 | FAIL |
| host https://localhost:8443 reaches API | 200 | 000 | FAIL |

