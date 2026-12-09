# Public-repo hygiene (R3)

This repository is public. Do not commit:

- Lab / site IP addresses or OOB endpoints
- SSH key names or credentials
- Real BlueField serial numbers

## Enforcement

| Mechanism | What it does |
|-----------|----------------|
| `scripts/check-no-private-data.sh` | `git grep` denylist (subnets, key-name patterns, known serials) |
| `make check-no-private-data` | Runs that script |
| `make lint` | Depends on `check-no-private-data` |
| `.github/workflows/lint.yml` | Runs `make check-no-private-data` on every push/PR, then full lint |

## Local state

`working-directory/` is **gitignored**. Cluster dumps and GOAL paste logs stay
on the machine (or private storage), never on the default branch.

If a dump was ever committed historically, purge it from history before a
public claim; the check alone does not rewrite git history.
