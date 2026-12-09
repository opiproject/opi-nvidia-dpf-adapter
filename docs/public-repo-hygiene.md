# Public-repo hygiene (R3)

This repository is public. Do not commit:

- SSH key names or credentials
- Real BlueField serial numbers
- Personal workstation hostnames

Reference lab topology IPs documented in [github.com/opiproject/lab](https://github.com/opiproject/lab) (OOB VIP, ping nets, etc.) are allowed in docs and scripts.

## Enforcement

| Mechanism | What it does |
|-----------|----------------|
| `scripts/check-no-private-data.sh` | `git grep` denylist (key-name patterns, known serials, personal hostnames) |
| `make check-no-private-data` | Runs that script |
| `make lint` | Depends on `check-no-private-data` |
| `.github/workflows/lint.yml` | Runs `make check-no-private-data` on every push/PR, then full lint |

## Local state

`working-directory/` is **gitignored**. Cluster dumps and GOAL paste logs stay
on the machine (or private storage), never on the default branch.

If a dump was ever committed historically, purge it from history before a
public claim; the check alone does not rewrite git history.
