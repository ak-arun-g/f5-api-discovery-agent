# Contributing

Thanks for helping out. Requirements: Docker, GNU make.

```bash
make help                                   # all targets
make lint                                   # shellcheck + python syntax
make e2e                                    # shipper -> mock CE end-to-end
make rpm-test DISTRO=alma9 ARCH=x86_64      # build + install/run one combination
```

## Adding a distro

1. Confirm upstream packages exist: `https://packages.fluentbit.io/<path>/fluent-bit-<ver>-1.<arch>.rpm`.
2. Add one line to `docker/distros.sh` (base image, upstream path, dist tag) and to `DISTROS` in the `Makefile`
   and the matrix in `.github/workflows/ci.yml`.
3. Run `make rpm-test DISTRO=<new>` on a host of the matching architecture.

## Notes

- Test the architecture of your Docker host. A foreign architecture runs under qemu, which crashes Fluent Bit.
- Spec files must stay buildable on old RPM (4.11, Amazon Linux 2): avoid macros that are undefined there.
- Do not commit built RPMs or `packaging/agent/inputs/*.rpm`; `dist/` is git-ignored.
