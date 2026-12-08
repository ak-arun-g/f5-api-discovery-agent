# f5-api-discovery-agent

An RPM-packaged log shipper that tails JSON-lines API telemetry and forwards it over HTTPS/mTLS to an F5 Distributed Cloud Customer Edge (CE).

It repackages an unmodified upstream [Fluent Bit](https://fluentbit.io) binary with a hardened systemd unit, a config template and an offline-installable RPM. The upstream RPM's GPG signature and SHA-256 are verified at build time.

> **Unofficial project.** This is a community project and is not affiliated with or supported by F5, Inc. or the Fluent Bit project. F5 and Fluent Bit are trademarks of their respective owners.

## Quick start

```bash
make help        # list all targets
make rpm         # build dist/f5-api-discovery-agent.rpm (EL9, x86_64); needs Docker
make test        # lint + Docker E2E + install/run test on every distro
```

Build for other environments:

```bash
make rpm DISTRO=alma9 ARCH=x86_64   # pick a distro and architecture
make rpm FLB_VERSION=5.1.5          # pin a Fluent Bit release
make rpm-all                        # every distro x arch into dist/<distro>-<arch>/
make rpm-verify                     # check the dist/ checksum
```

| `DISTRO=` | Base image | RPM dist tag |
|---|---|---|
| `rocky9` (default), `rocky8` | rockylinux:9 / :8 | `.el9` / `.el8` |
| `alma9`, `alma8` | almalinux:9 / :8 | `.el9` / `.el8` |
| `centos9` | CentOS Stream 9 | `.el9` |
| `al2023` | amazonlinux:2023 | `.amzn2023` |
| `al2` | amazonlinux:2 | `.amzn2` |

`ARCH=` is `x86_64` or `aarch64`. Oracle Linux is not supported because Fluent Bit publishes no packages for it.

## Testing

| Command | What it checks |
|---|---|
| `make rpm*` | Upstream GPG signature and SHA-256, RPM metadata and layout, licence files, no embedded credentials |
| `make rpm-test DISTRO=al2023 ARCH=aarch64` | Installs the RPM in a clean container of that distro with `dnf`/`yum` (real dependency resolution), then checks user, files, `rpm -V` and shared libraries. It runs `--dry-run` on the shipped config, tails a log line to a local sink and checks the URI and auth header, then removes the package |
| `make e2e` | Docker stack: sample segments -> agent -> mock CE; checks the 13-field schema, base64 payloads and header redaction |
| `make test` | `lint` + `e2e` + `rpm-test` for the Docker host's native architecture on every distro |

> Run `rpm-test` for the architecture that matches your Docker host. A foreign architecture runs under qemu, which crashes Fluent Bit (segfault). Test the other architecture on a native runner or a real host. The GitHub Actions workflow in `.github/workflows/ci.yml` does this: it runs every distro on both x86_64 and aarch64 runners.

Output goes to `dist/` (git-ignored). See [docs/agent/RPM_BUILD_GUIDE.md](docs/agent/RPM_BUILD_GUIDE.md) for the details.

## Install

```bash
sudo dnf install -y ./dist/f5-api-discovery-agent.rpm
```

Then configure certificates, `agent.env` and `agent.conf` as described in [docs/agent/INSTALL.md](docs/agent/INSTALL.md). It covers local-file tailing and a central collector reading from an NFS share.

## Input and output

- **Input:** JSON-lines records in the 13-field CE format (`method`, `url`, `client_ip`, `request_timestamp`, `response_timestamp`, `rsp_status`, `req_id`, `dst`, `rsp_code_details`, `req_headers`, `rsp_headers`, `req_payload`, `rsp_payload`), read from `/var/log/telemetry/telemetry.log` or a configurable path or glob. Any producer can write these; the agent has no dependency on a specific web server.
- **Output:** `POST https://<CE_HOST>:<CE_PORT>/logs/third_party_application/access`, authenticated with an API token header.

## Layout

```
packaging/agent/   RPM spec, systemd unit, config templates, build and verification scripts
docker/            RPM build helper and the Docker E2E stack (shipper + mock CE + test runner)
docs/agent/        install and RPM build guides
```

## License

Apache License 2.0, see [LICENSE](LICENSE). The RPM bundles upstream Fluent Bit (Apache-2.0); see `packaging/agent/SOURCES/THIRD_PARTY_NOTICES.txt`.
