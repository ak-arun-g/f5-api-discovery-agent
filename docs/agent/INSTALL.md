# F5 API Discovery Agent — Installation & Setup Guide

This guide covers the RPM packaging and configuration files for the **F5 API Discovery Agent** (`f5-api-discovery-agent`).

If you want to build or customize the RPM for different versions or Linux distributions, see [RPM_BUILD_GUIDE.md](RPM_BUILD_GUIDE.md).

---

## 1. Repository Layout

```text
packaging/agent/
├── build-rpm.sh                                      # Builds the RPM package
├── inputs/
│   └── inputs.manifest.env                           # Pinned Fluent Bit version, OS, arch, and SHA-256
├── SPECS/
│   └── f5-api-discovery-agent.spec                   # RPM spec file
├── SOURCES/
│   ├── f5-api-discovery-agent.service                # Hardened systemd service
│   ├── agent.conf.example                            # Main agent configuration template
│   ├── agent.env.example                             # Environment variables (host, port, token)
│   ├── parsers.conf                                  # JSON telemetry log parser
│   ├── logrotate-f5-api-discovery-agent.conf.example # Logrotate template
│   ├── LICENSE-APACHE-2.0.txt                        # Apache 2.0 License
│   ├── THIRD_PARTY_NOTICES.txt                       # Third-party attribution notices
│   ├── components.json                               # Component inventory
│   └── README.md                                     # Packaged quick-reference doc
└── scripts/
    ├── fetch-fluentbit-el9.sh                        # Downloads upstream Fluent Bit RPM & GPG key
    ├── verify-inputs.sh                              # Verifies inputs before building
    ├── verify-rpm.sh                                 # Verifies built RPM integrity
    └── smoke-test.sh                                 # End-to-end VM test script
```

---

## 2. Step-by-Step Installation from Scratch (Target Server)

### Step 1: Copy and Verify the RPM
Copy the generated RPM (`f5-api-discovery-agent-<version>-<release>.<arch>.rpm` or `f5-api-discovery-agent.rpm`) and its `.sha256` file to the target server, then verify the checksum:

```bash
sha256sum -c f5-api-discovery-agent.rpm.sha256
```

### Step 2: Install the RPM Offline
Install the package using `dnf` (or `rpm`):

```bash
sudo dnf install -y --disablerepo="*" ./f5-api-discovery-agent.rpm   # use yum on Amazon Linux 2
```

What this step does automatically:
- Creates the non-login system user and group `f5-api-discovery-agent`.
- Installs the binary at `/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent`.
- Creates `/etc/f5-api-discovery-agent/` (configuration) and `/var/lib/f5-api-discovery-agent/` (state/buffers).
- Installs `/usr/lib/systemd/system/f5-api-discovery-agent.service` (does **not** auto-start until configured).

---

## 3. Configure Log Directory & Permissions

The agent reads JSON-lines telemetry logs from `/var/log/telemetry/telemetry.log` as the `f5-api-discovery-agent` user.

> **Important:** Do **not** place telemetry logs in `/tmp`, `/var/tmp`, `/home`, or `/root` (`PrivateTmp=true` and `ProtectHome=true` are enabled in the systemd service).

Grant the `f5-api-discovery-agent` group read access to `/var/log/telemetry`:

```bash
# Create the telemetry log directory if it does not exist yet
sudo install -d -m 2750 /var/log/telemetry
sudo chgrp f5-api-discovery-agent /var/log/telemetry

# Or, if your application user (e.g., your web/app server account) owns /var/log/telemetry:
sudo usermod -a -G <app_group> f5-api-discovery-agent
sudo chmod 0750 /var/log/telemetry
```

---

## 4. Configure TLS Certificates, Credentials & Agent Config

### Step 1: Place TLS Certificates
Copy your F5 Distributed Cloud Customer Edge (CE) CA certificate (and client certificate/key if using mTLS) into `/etc/f5-api-discovery-agent/certs/`:

```bash
sudo cp server_ca.crt /etc/f5-api-discovery-agent/certs/
# Optional (only if mTLS client authentication is required):
# sudo cp client.crt client.key /etc/f5-api-discovery-agent/certs/

sudo chown -R root:f5-api-discovery-agent /etc/f5-api-discovery-agent/certs
sudo chmod 0640 /etc/f5-api-discovery-agent/certs/*
```

### Step 2: Create `/etc/f5-api-discovery-agent/agent.env`
Copy the environment template and set your F5 CE endpoint and token:

```bash
sudo cp -p /etc/f5-api-discovery-agent/agent.env.example /etc/f5-api-discovery-agent/agent.env
sudo chown root:f5-api-discovery-agent /etc/f5-api-discovery-agent/agent.env
sudo chmod 0640 /etc/f5-api-discovery-agent/agent.env
sudo vi /etc/f5-api-discovery-agent/agent.env
```

Set the values in `/etc/f5-api-discovery-agent/agent.env`:
```ini
CE_HOST=ce.your-domain.internal
CE_PORT=18093
F5_TOKEN=your_actual_token_here
```

### Step 3: Create `/etc/f5-api-discovery-agent/agent.conf`
Copy the configuration template:

```bash
sudo cp -p /etc/f5-api-discovery-agent/agent.conf.example /etc/f5-api-discovery-agent/agent.conf
sudo chown root:f5-api-discovery-agent /etc/f5-api-discovery-agent/agent.conf
sudo chmod 0640 /etc/f5-api-discovery-agent/agent.conf
```

*(Optional)* Edit `/etc/f5-api-discovery-agent/agent.conf` if you need to change the input log path (`/var/log/telemetry/telemetry.log`), uncomment `tls.crt_file` / `tls.key_file` for mTLS, or configure an HTTP `Proxy`.

### Option: Central Collector Reading Multiple Servers from an NFS Share
If multiple servers write logs to per-server folders on a shared NFS mount (e.g., `/mnt/telemetry/server1/telemetry.log`, `/mnt/telemetry/server2/telemetry.log`), you can use the **exact same RPM without rebuilding**. Simply update `[INPUT]` in `/etc/f5-api-discovery-agent/agent.conf`:

```ini
[INPUT]
    Name                      tail
    Path                      /mnt/telemetry/*/telemetry.log
    # Required for NFS mounts because remote NFS writes do not trigger local Linux inotify events:
    Inotify_Watcher           false
    Tag                       telemetry
    Parser                    telemetry_json
    DB                        /var/lib/f5-api-discovery-agent/flb-tail.db
```

And to ensure the service waits for `/mnt/telemetry` to mount on boot:
```bash
sudo mkdir -p /etc/systemd/system/f5-api-discovery-agent.service.d
cat << 'EOF' | sudo tee /etc/systemd/system/f5-api-discovery-agent.service.d/nfs-mount.conf
[Unit]
RequiresMountsFor=/mnt/telemetry
EOF
sudo systemctl daemon-reload
```

---

## 5. Test Configuration & Start the Service

### Step 1: Run a Configuration Dry-Run Test
Verify the configuration before starting the service:

```bash
sudo -u f5-api-discovery-agent /bin/bash -c '
  set -a
  source /etc/f5-api-discovery-agent/agent.env
  set +a
  /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent \
    -c /etc/f5-api-discovery-agent/agent.conf \
    --dry-run
'
```

### Step 2: Enable and Start the Systemd Service
```bash
sudo systemctl daemon-reload
sudo systemctl enable --now f5-api-discovery-agent.service
```

### Step 3: Check Service Status & Logs
```bash
sudo systemctl status f5-api-discovery-agent.service
sudo journalctl -u f5-api-discovery-agent.service -f
```

---

## 6. Optional: Enable Log Rotation

To automatically rotate `/var/log/telemetry/telemetry*.log`, copy the included `logrotate` configuration to `/etc/logrotate.d/`:

```bash
sudo cp /etc/f5-api-discovery-agent/logrotate-f5-api-discovery-agent.conf.example \
  /etc/logrotate.d/f5-api-discovery-agent
sudo chmod 0644 /etc/logrotate.d/f5-api-discovery-agent
```

---

## 7. Upgrade & Uninstall Commands

### Upgrade the Package
Upgrading preserves your existing `/etc/f5-api-discovery-agent/agent.conf` and `/etc/f5-api-discovery-agent/agent.env`:

```bash
sudo dnf upgrade -y --disablerepo='*' ./f5-api-discovery-agent-<new-version>.rpm
sudo systemctl restart f5-api-discovery-agent.service
```

### Stop and Uninstall the Package
```bash
sudo systemctl disable --now f5-api-discovery-agent.service
sudo dnf remove -y f5-api-discovery-agent
```

*(To completely remove all saved state, buffers, and configuration files when permanently decommissioning the server:)*
```bash
sudo rm -rf /var/lib/f5-api-discovery-agent /etc/f5-api-discovery-agent
```

