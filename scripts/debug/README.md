# Debug overlays

These files are not part of the released adapter image.

`u4-ready-only.patch` is a temporary overlay for
[opiproject/dpu-operator#9](https://github.com/opiproject/dpu-operator/pull/9)
(Ready-only status merge). Developer bring-up applies it to a local
dpu-operator tree until that PR merges. Do not publish an operator image
that carries the patch as if it were upstream.
