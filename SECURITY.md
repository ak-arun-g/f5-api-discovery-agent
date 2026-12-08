# Security Policy

## Reporting a vulnerability

Please do **not** open a public issue for security problems. Use GitHub's
[private vulnerability reporting](../../security/advisories/new) on this repository.

Include the affected version, distro/arch, and steps to reproduce. You can expect an
acknowledgement within a few days.

## Scope

This project repackages an unmodified upstream [Fluent Bit](https://fluentbit.io) binary.
Vulnerabilities in Fluent Bit itself should be reported to the
[Fluent Bit project](https://github.com/fluent/fluent-bit/security). Issues in this repository's
packaging, systemd unit, default configuration or build scripts are in scope here.

## Handling secrets

Never commit tokens, certificates or private keys. The agent reads its token from
`/etc/f5-api-discovery-agent/agent.env` (mode 0640), not from the command line.
