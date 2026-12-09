# Lab whereabouts (step 7 / `default-sriov-net`)

Pinned from a passing dh5 run + upstream **v0.9.4**.

| Piece | Source |
|---|---|
| CRDs + `install.yaml` | Vendored here (from live cluster, cleaned; image pinned) |
| `whereabouts` CNI binary | Downloaded by `scripts/platform/install-whereabouts.sh` (`whereabouts-amd64`) into `/opt/cni/bin` **and** `/var/lib/rancher/k3s/data/cni` |

Do **not** commit the live-state `.tgz` or the ~40 MB binary into git. Keep that tarball off-box as wipe insurance.

```bash
make platform-install-whereabouts
# or: make platform-prepare   # calls the install script
```
