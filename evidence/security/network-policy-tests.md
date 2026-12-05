# NetworkPolicy enforcement tests

- Run: 2026-12-05 16:21:40 +01:00
- CNI: Calico
- Result: All 4 tests passed.

| Test | Expected | Actual | Result |
|---|---|---|---|
| Platform test pod -> API DNS | allow | connected | PASS |
| Platform test pod -> PostgreSQL DNS | allow | connected | PASS |
| Secrets test pod -> OpenBao DNS | allow | connected | PASS |
| Gateway -> API | allow | connected | PASS |
