# Makefile — f5-api-discovery-agent (Fluent Bit based log shipper, packaged as an RPM)
#
# Run `make help` for targets. Build-environment knobs (override on the command line):
#   make rpm DISTRO=alma9 ARCH=x86_64 FLB_VERSION=5.1.5

DISTRO      ?= rocky9
ARCH        ?= x86_64
FLB_VERSION ?= 5.1.5

.PHONY: help rpm rpm-verify rpm-test rpm-all test-native test e2e lint clean

help:
	@echo "RPM build (requires Docker):"
	@echo "  make rpm               knobs: DISTRO=$(DISTROS)"
	@echo "                                ARCH=x86_64|aarch64 FLB_VERSION=x.y.z"
	@echo "  make rpm-verify        verify checksum of dist/f5-api-discovery-agent.rpm"
	@echo "  make rpm-all           build every distro x arch into dist/<distro>-<arch>/"
	@echo "Test:"
	@echo "  make rpm-test          build + install/run the RPM in a clean container (DISTRO=, ARCH=)"
	@echo "  make test-native       rpm-test for the Docker host's native arch on every distro"
	@echo "  make test              lint + e2e + test-native"
	@echo "  make e2e               Docker E2E: sample segments -> agent -> mock CE"
	@echo "  make lint              shellcheck (local or Docker) + python syntax check"
	@echo "Cleanup:"
	@echo "  make clean             remove dist/"

DISTROS := rocky9 rocky8 alma9 alma8 centos9 al2023 al2
ARCHES  := x86_64 aarch64
NATIVE_ARCH := $(shell uname -m | sed -e 's/arm64/aarch64/' -e 's/amd64/x86_64/')

rpm:
	DISTRO=$(DISTRO) ARCH=$(ARCH) FLB_VERSION=$(FLB_VERSION) bash docker/build-rpm-offline.sh

# Build every supported distro x arch, each into dist/<distro>-<arch>/.
rpm-all:
	@for d in $(DISTROS); do for a in $(ARCHES); do \
	    $(MAKE) --no-print-directory rpm DISTRO=$$d ARCH=$$a OUT_DIR=$(CURDIR)/dist/$$d-$$a || exit 1; \
	done; done

# Build, then install/run the RPM in a clean container of the same distro.
# NOTE: a non-native ARCH runs under qemu, which crashes Fluent Bit's JIT (segfault).
# Test the host's native arch locally; test the other arch on a native runner (CI).
rpm-test:
	$(MAKE) rpm DISTRO=$(DISTRO) ARCH=$(ARCH) OUT_DIR=$(CURDIR)/dist/$(DISTRO)-$(ARCH)
	bash docker/test-rpm-install.sh dist/$(DISTRO)-$(ARCH)/f5-api-discovery-agent.rpm $(DISTRO) $(ARCH)

test-native:
	@for d in $(DISTROS); do $(MAKE) --no-print-directory rpm-test DISTRO=$$d ARCH=$(NATIVE_ARCH) || exit 1; done

test: lint e2e test-native

rpm-verify:
	@ls dist/*.rpm >/dev/null 2>&1 || { echo "no RPMs in dist/ - run 'make rpm'"; exit 1; }
	@cd dist && { sha256sum -c f5-api-discovery-agent.rpm.sha256 2>/dev/null || shasum -a 256 -c f5-api-discovery-agent.rpm.sha256; }
	@if command -v rpm >/dev/null 2>&1; then rpm -qpi dist/f5-api-discovery-agent.rpm; else echo "(rpm not installed; skipped metadata)"; fi

e2e:
	bash docker/run_e2e.sh

SHELL_SCRIPTS := docker/*.sh packaging/agent/build-rpm.sh packaging/agent/scripts/*.sh

# Uses a local shellcheck if present, otherwise the official Docker image (same as CI).
lint:
	@if command -v shellcheck >/dev/null 2>&1; then \
	    shellcheck $(SHELL_SCRIPTS); \
	else \
	    docker run --rm -v "$(CURDIR):/mnt" -w /mnt koalaman/shellcheck:stable $(SHELL_SCRIPTS); \
	fi
	@python3 -c "import ast,glob; [ast.parse(open(f).read(), f) for f in glob.glob('docker/*.py')]" && echo "python syntax OK"

clean:
	rm -rf dist
