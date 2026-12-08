# F5 API Discovery Agent — Quick Reference Guide

> **RELEASE STATUS NOTICE**
>
> “Beta evaluation package for a limited, authorized proof of concept.
> Not intended for production use. This package has not completed the
> general-availability release process. Support and permitted use are
> subject to the agreed POC terms.”

---

## 1. Installed Paths

| Component | Path | Permissions & Owner |
| :--- | :--- | :--- |
| Agent Executable | `/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent` | `0755` (`root:root`) |
| Configuration Directory | `/etc/f5-api-discovery-agent/` | `0750` (`root:f5-api-discovery-agent`) |
| Operational Config | `/etc/f5-api-discovery-agent/agent.conf` | `0640` (`root:f5-api-discovery-agent`) |
| Environment / Secrets | `/etc/f5-api-discovery-agent/agent.env` | `0640` (`root:f5-api-discovery-agent`) |
| TLS Certificates | `/etc/f5-api-discovery-agent/certs/` | `0750` (`root:f5-api-discovery-agent`) |
| Runtime State & Buffers | `/var/lib/f5-api-discovery-agent/` | `0700` (`f5-api-discovery-agent:f5-api-discovery-agent`) |
| Systemd Service | `/usr/lib/systemd/system/f5-api-discovery-agent.service` | `0644` (`root:root`) |
| Licenses & Notices | `/usr/share/licenses/f5-api-discovery-agent/` & `/usr/share/doc/f5-api-discovery-agent/` | `0644` (`root:root`) |

This package redistributes an unmodified upstream Fluent Bit executable renamed to `/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent`. See `THIRD_PARTY_NOTICES.txt` and `LICENSE-APACHE-2.0.txt` in this directory for open-source license and attribution details.

---

## 2. Quick Setup After RPM Installation

1. **Ensure the agent can read your telemetry log directory (`/var/log/telemetry`):**
   ```bash
   sudo install -d -o root -g f5-api-discovery-agent -m 2750 /var/log/telemetry
   ```
   *(Do not place telemetry logs under `/tmp`, `/var/tmp`, `/home`, or `/root` because `f5-api-discovery-agent.service` enables `PrivateTmp=true` and `ProtectHome=true`.)*

2. **Copy and edit the configuration and environment files:**
   ```bash
   sudo cp -p /etc/f5-api-discovery-agent/agent.env.example /etc/f5-api-discovery-agent/agent.env
   sudo cp -p /etc/f5-api-discovery-agent/agent.conf.example /etc/f5-api-discovery-agent/agent.conf
   sudo chown root:f5-api-discovery-agent /etc/f5-api-discovery-agent/agent.env /etc/f5-api-discovery-agent/agent.conf
   sudo chmod 0640 /etc/f5-api-discovery-agent/agent.env /etc/f5-api-discovery-agent/agent.conf
   ```
   Edit `/etc/f5-api-discovery-agent/agent.env` to set `CE_HOST`, `CE_PORT`, and `F5_TOKEN`, and place your TLS certificates (`server_ca.crt`, `client.crt`, `client.key`) in `/etc/f5-api-discovery-agent/certs/` (`0640`, owned by `root:f5-api-discovery-agent`).

3. **Validate the configuration:**
   ```bash
   sudo -u f5-api-discovery-agent /bin/bash -c '
     set -a
     source /etc/f5-api-discovery-agent/agent.env
     set +a
     /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent -c /etc/f5-api-discovery-agent/agent.conf --dry-run
   '
   ```

4. **Enable and start the service:**
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now f5-api-discovery-agent.service
   sudo systemctl status f5-api-discovery-agent.service
   ```
