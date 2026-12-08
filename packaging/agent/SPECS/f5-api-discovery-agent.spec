# ==============================================================================
# RPM Spec File: f5-api-discovery-agent (F5 API Discovery Agent)
# ==============================================================================

# Narrowly scoped macro overrides for repackaging a prebuilt ELF executable:
# 1. Disable debuginfo extraction because we do not compile from source in %%build
#    and must preserve the upstream binary unmodified.
%global debug_package %{nil}

# 2. Disable post-install ELF stripping and comment/note mutation so the
#    installed binary (/opt/f5/api-discovery-agent/bin/f5-api-discovery-agent)
#    remains byte-for-byte identical to the verified upstream Fluent Bit binary.
#    NOTE: Automatic ELF dependency generation (AutoReqProv / rpmdeps) remains
#    ENABLED so all DT_NEEDED shared libraries (glibc, openssl, systemd, etc.)
#    are accurately recorded in RPM metadata.
%global __strip /bin/true
%global __objdump /bin/true
%global __brp_strip %{nil}
%global __brp_strip_comment_note %{nil}
%global __brp_strip_static_archive %{nil}
%global __brp_elfperms %{nil}

# Old RPM (EL7 / Amazon Linux 2, RPM 4.11) cannot take %%license in a %%files -f list.
%if 0%{?amzn} == 2 || 0%{?rhel} == 7
%global lic_kw_files %%doc
%else
%global lic_kw_files %%license
%endif

%global pkg_user  f5-api-discovery-agent
%global pkg_group f5-api-discovery-agent
%global install_root /opt/f5/api-discovery-agent
%global config_root  /etc/f5-api-discovery-agent
%global state_root   /var/lib/f5-api-discovery-agent
%global doc_root     %{_datadir}/doc/%{name}

Name:           f5-api-discovery-agent
Version:        %{?_pkg_version}%{!?_pkg_version:0.1.0}
Release:        %{?_pkg_release}%{!?_pkg_release:0.1.beta1}%{?dist}
Summary:        F5 API Discovery Agent - API Telemetry Forwarder

# Composite SPDX license expression reflecting:
# - Apache-2.0: Upstream Fluent Bit core and Apache-2.0 embedded libraries
# - MIT / BSD-2-Clause / BSD-3-Clause / ISC / BSL-1.0: Embedded libraries in
#   upstream Fluent Bit (luajit, c-ares, nghttp2, miniz, jsmn, zstd, snappy,
#   xxhash, onigmo, flb_libco, msgpack)
# - Apache-2.0: First-party packaging & configuration
License:        Apache-2.0 AND MIT AND BSD-2-Clause AND BSD-3-Clause AND ISC AND BSL-1.0
URL:            https://www.f5.com/

Source0:        %{name}-%{version}-payload.tar.gz

# systemd-rpm-macros exists on EL8+/AL2023; on EL7/AL2 the macros ship in the systemd package.
%if 0%{?amzn} == 2 || 0%{?rhel} == 7
BuildRequires:  systemd
%else
BuildRequires:  systemd-rpm-macros
%endif
BuildRequires:  coreutils
Requires(pre):  shadow-utils
Requires(pre):  glibc-common
Requires(pre):  coreutils
%{?systemd_requires}

# Keep automatic shared-library dependency resolution enabled
AutoReqProv:    yes

%description
F5 API Discovery Agent is a telemetry forwarder that tails JSON-lines API
telemetry logs and securely forwards them over HTTPS/mTLS to an authorized F5
Distributed Cloud Customer Edge (CE) endpoint.

Beta evaluation package for a limited, authorized proof of concept. Not
intended for production use. This package bundles an unmodified upstream
Fluent Bit binary renamed to /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent.
See /usr/share/doc/f5-api-discovery-agent/THIRD_PARTY_NOTICES.txt and
/usr/share/licenses/f5-api-discovery-agent/ for complete licensing and
third-party attribution disclosures.

%prep
%setup -q -n %{name}-%{version}-payload

%build
# No compilation performed: this package redistributes a pre-verified,
# unmodified upstream Fluent Bit executable. Verify pre-build hash record exists.
test -f payload/ORIG_BINARY.sha256
test -f payload/bin/f5-api-discovery-agent

%install
rm -rf %{buildroot}

# 1. Install directory hierarchy
install -d -m 0755 %{buildroot}/opt/f5
install -d -m 0755 %{buildroot}%{install_root}
install -d -m 0755 %{buildroot}%{install_root}/bin
install -d -m 0755 %{buildroot}%{install_root}/lib

# 2. Copy the Fluent Bit executable unchanged (preserving exact bytes)
install -p -m 0755 payload/bin/f5-api-discovery-agent \
    %{buildroot}%{install_root}/bin/f5-api-discovery-agent

# 2a. Install the entrypoint wrapper (suppresses upstream banner, renames log tag)
install -p -m 0755 configs/f5-api-discovery-entrypoint \
    %{buildroot}%{install_root}/bin/f5-api-discovery-entrypoint

# 3. Copy upstream plugins / runtime assets if present in the upstream build
: > optional-files.lst
# Old RPM (EL7 / Amazon Linux 2, RPM 4.11) has no license-file directive: use doc there.
%if 0%{?amzn} == 2 || 0%{?rhel} == 7
LIC_KW='%%doc'
%else
LIC_KW='%%license'
%endif
if [ -d payload/lib ] && [ -n "$(ls -A payload/lib 2>/dev/null)" ]; then
    cp -a payload/lib/. %{buildroot}%{install_root}/lib/
    (
        cd %{buildroot}
        find .%{install_root}/lib -mindepth 1 -type d | sed 's|^\.|%dir %attr(0755, root, root) |'
        find .%{install_root}/lib -mindepth 1 \( -type f -o -type l \) | sed 's|^\.|%attr(-, root, root) |'
    ) >> optional-files.lst
fi

# 4. Install configuration directory and templates
install -d -m 0750 %{buildroot}%{config_root}
install -d -m 0750 %{buildroot}%{config_root}/certs
install -p -m 0640 configs/agent.conf.example %{buildroot}%{config_root}/agent.conf.example
install -p -m 0640 configs/agent.env.example %{buildroot}%{config_root}/agent.env.example
install -p -m 0640 configs/parsers.conf %{buildroot}%{config_root}/parsers.conf
install -p -m 0640 configs/logrotate-f5-api-discovery-agent.conf.example \
    %{buildroot}%{config_root}/logrotate-f5-api-discovery-agent.conf.example

# Create ghost targets for administrator-provisioned operational config and env
# so RPM tracks ownership/permissions and preserves them across upgrades, while
# keeping them absent on fresh install until the admin configures them.
touch %{buildroot}%{config_root}/agent.conf
touch %{buildroot}%{config_root}/agent.env

# 5. Install runtime state directory (0700, owned by f5-api-discovery-agent)
install -d -m 0700 %{buildroot}%{state_root}
install -d -m 0700 %{buildroot}%{state_root}/storage

# 6. Install hardened systemd unit
install -d -m 0755 %{buildroot}%{_unitdir}
install -p -m 0644 systemd/f5-api-discovery-agent.service \
    %{buildroot}%{_unitdir}/f5-api-discovery-agent.service

# 7. Install licenses, notices, component inventory, and documentation into
#    /usr/share/doc/f5-api-discovery-agent/.
#    NOTE: In %%files below, mandatory license and notice files in BOTH
#    %%{_licensedir}/%%{name} AND %%{doc_root} are marked with %%license so that
#    installing with --excludedocs (tsflags=nodocs) retains them in both paths.
install -d -m 0755 %{buildroot}%{doc_root}
install -p -m 0644 docs/LICENSE-APACHE-2.0.txt %{buildroot}%{doc_root}/LICENSE-APACHE-2.0.txt
install -p -m 0644 docs/THIRD_PARTY_NOTICES.txt %{buildroot}%{doc_root}/THIRD_PARTY_NOTICES.txt
install -p -m 0644 docs/components.json %{buildroot}%{doc_root}/components.json
install -p -m 0644 docs/README.md %{buildroot}%{doc_root}/README.md
if [ -f docs/UPSTREAM_LICENSE.txt ]; then
    install -p -m 0644 docs/UPSTREAM_LICENSE.txt %{buildroot}%{doc_root}/UPSTREAM_LICENSE.txt
    printf '%%s %%%%attr(0644, root, root) %{doc_root}/UPSTREAM_LICENSE.txt\n' "$LIC_KW" >> optional-files.lst
fi
if [ -f docs/UPSTREAM_NOTICE.txt ]; then
    install -p -m 0644 docs/UPSTREAM_NOTICE.txt %{buildroot}%{doc_root}/UPSTREAM_NOTICE.txt
    printf '%%s %%%%attr(0644, root, root) %{doc_root}/UPSTREAM_NOTICE.txt\n' "$LIC_KW" >> optional-files.lst
fi
if [ -f docs/UPSTREAM_NOTICE_STATUS.txt ]; then
    install -p -m 0644 docs/UPSTREAM_NOTICE_STATUS.txt %{buildroot}%{doc_root}/UPSTREAM_NOTICE_STATUS.txt
fi

%check
# Verify that the staged executable in %%{buildroot} is byte-for-byte identical
# to the original upstream Fluent Bit executable.
EXPECTED_SHA256="$(awk '{print $1}' payload/ORIG_BINARY.sha256)"
ACTUAL_SHA256="$(sha256sum %{buildroot}%{install_root}/bin/f5-api-discovery-agent | awk '{print $1}')"
if [ "${EXPECTED_SHA256}" != "${ACTUAL_SHA256}" ]; then
    echo "FATAL: Installed binary SHA-256 (${ACTUAL_SHA256}) does not match upstream binary SHA-256 (${EXPECTED_SHA256})!" >&2
    exit 1
fi

%pre
# 1. Ensure dedicated system group exists and validate if pre-existing
if getent group %{pkg_group} >/dev/null 2>&1; then
    EXISTING_GID="$(getent group %{pkg_group} | cut -d: -f3)"
    if [ "${EXISTING_GID}" -eq 0 ]; then
        echo "ERROR: Pre-existing group %{pkg_group} has GID 0 (root). Refusing installation." >&2
        exit 1
    fi
else
    groupadd -r %{pkg_group}
fi

# 2. Ensure dedicated system user exists and strictly validate if pre-existing
if getent passwd %{pkg_user} >/dev/null 2>&1; then
    USER_ENTRY="$(getent passwd %{pkg_user})"
    EXISTING_UID="$(printf '%s' "${USER_ENTRY}" | cut -d: -f3)"
    EXISTING_GID="$(printf '%s' "${USER_ENTRY}" | cut -d: -f4)"
    EXISTING_SHELL="$(printf '%s' "${USER_ENTRY}" | cut -d: -f7)"
    EXPECTED_GID="$(getent group %{pkg_group} | cut -d: -f3)"

    if [ "${EXISTING_UID}" -eq 0 ] || [ "${EXISTING_UID}" -ge 1000 ]; then
        echo "ERROR: Pre-existing user %{pkg_user} has unsafe UID ${EXISTING_UID} (must be non-zero system UID < 1000)." >&2
        exit 1
    fi
    if [ "${EXISTING_GID}" != "${EXPECTED_GID}" ]; then
        echo "ERROR: Pre-existing user %{pkg_user} primary GID (${EXISTING_GID}) does not match group %{pkg_group} (${EXPECTED_GID})." >&2
        exit 1
    fi
    case "${EXISTING_SHELL}" in
        /sbin/nologin|/usr/sbin/nologin|/bin/false) ;;
        *)
            echo "ERROR: Pre-existing user %{pkg_user} has interactive shell '${EXISTING_SHELL}' (expected /sbin/nologin)." >&2
            exit 1
            ;;
    esac
    if [ -r /etc/shadow ]; then
        PW_HASH="$(awk -F: -v u="%{pkg_user}" '$1 == u {print $2}' /etc/shadow)"
        case "${PW_HASH}" in
            '!'*|'*'*|''|'!!') ;;
            *)
                echo "ERROR: Pre-existing user %{pkg_user} has a usable password hash in /etc/shadow. Lock the account before installing." >&2
                exit 1
                ;;
        esac
    fi
else
    useradd -r -g %{pkg_group} -d %{state_root} -s /sbin/nologin \
        -c "F5 API Discovery Agent service account" %{pkg_user}
fi

%post
%systemd_post f5-api-discovery-agent.service

%preun
%systemd_preun f5-api-discovery-agent.service

%postun
# Intentionally use %%systemd_postun (daemon-reload only) rather than
# %%systemd_postun_with_restart so package upgrades never trigger unexpected
# service restarts without explicit administrator control.
# Never remove the service account or /var/lib/f5-api-discovery-agent on uninstall.
%systemd_postun f5-api-discovery-agent.service

%files -f optional-files.lst
# Standard RPM license directory (/usr/share/licenses/f5-api-discovery-agent/)
%{lic_kw_files} docs/LICENSE-APACHE-2.0.txt
%{lic_kw_files} docs/THIRD_PARTY_NOTICES.txt
%{lic_kw_files} docs/components.json
%{lic_kw_files} docs/UPSTREAM_NOTICE_STATUS.txt

# Requested license and documentation directory (/usr/share/doc/f5-api-discovery-agent/)
# Marking the license/notice files here with %%license (RPMFILE_LICENSE) ensures
# they are ALWAYS installed even when rpm --excludedocs / tsflags=nodocs is used.
%dir %attr(0755, root, root) %{doc_root}
%{lic_kw_files} %attr(0644, root, root) %{doc_root}/LICENSE-APACHE-2.0.txt
%{lic_kw_files} %attr(0644, root, root) %{doc_root}/THIRD_PARTY_NOTICES.txt
%{lic_kw_files} %attr(0644, root, root) %{doc_root}/components.json
%{lic_kw_files} %attr(0644, root, root) %{doc_root}/UPSTREAM_NOTICE_STATUS.txt
%doc %attr(0644, root, root) %{doc_root}/README.md

# Installation tree (/opt/f5/api-discovery-agent) — strictly root-owned
%dir %attr(0755, root, root) /opt/f5
%dir %attr(0755, root, root) %{install_root}
%dir %attr(0755, root, root) %{install_root}/bin
%dir %attr(0755, root, root) %{install_root}/lib
%attr(0755, root, root) %{install_root}/bin/f5-api-discovery-agent
%attr(0755, root, root) %{install_root}/bin/f5-api-discovery-entrypoint

# Configuration tree (/etc/f5-api-discovery-agent) — root:f5-api-discovery-agent
%dir %attr(0750, root, %{pkg_group}) %{config_root}
%dir %attr(0750, root, %{pkg_group}) %{config_root}/certs
%attr(0640, root, %{pkg_group}) %{config_root}/agent.conf.example
%attr(0640, root, %{pkg_group}) %{config_root}/agent.env.example
%attr(0640, root, %{pkg_group}) %{config_root}/logrotate-f5-api-discovery-agent.conf.example
%config(noreplace) %attr(0640, root, %{pkg_group}) %{config_root}/parsers.conf
%ghost %config(noreplace) %attr(0640, root, %{pkg_group}) %{config_root}/agent.conf
%ghost %config(noreplace) %attr(0640, root, %{pkg_group}) %{config_root}/agent.env

# Runtime state tree (/var/lib/f5-api-discovery-agent) — 0700 service account
%dir %attr(0700, %{pkg_user}, %{pkg_group}) %{state_root}
%dir %attr(0700, %{pkg_user}, %{pkg_group}) %{state_root}/storage

# Systemd unit
%attr(0644, root, root) %{_unitdir}/f5-api-discovery-agent.service

%changelog
* Mon Nov 03 2026 F5 API Discovery Packaging Engineering <packaging@example.internal> - 1.1.0-1.0
- Suppress upstream Fluent Bit startup banner from logs.
- Rename [fluent bit] log tag to [f5-api-discovery-agent] in all log output.
- Install f5-api-discovery-entrypoint wrapper script alongside agent binary.
- Update systemd ExecStart to use entrypoint wrapper.

* Thu Oct 29 2026 F5 API Discovery Packaging Engineering <packaging@example.internal> - 0.1.0-0.1.beta1
- Initial Beta POC RPM packaging (f5-api-discovery-agent).
- Repackage unmodified Fluent Bit executable with byte-identity verification.
- Add hardened systemd service unit, least-privilege permissions, and Apache-2.0 disclosures.
