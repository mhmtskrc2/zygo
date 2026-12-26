.PHONY: help build test test-rust test-agent test-examples test-sdk test-sdk-python test-sdk-node test-sdk-elixir lint-linux \
        verify-mcp check check-linux test-linux \
        verify-linux verify-supervisor-linux verify-oom-linux verify-request-end-linux escape-linux dist-linux \
        fuzz-linux gvisor-linux verify-login-linux verify-shim verify-deps-linux \
        repro-blue-green-linux bench-record verify-api-linux verify-plugin-host verify-plugin-host-node vm-build vm-probe vm-kernel \
        verify-vm-pi use-cases-linux vm-use-cases-linux \
        syscall-tables conformance conformance-node conformance-node-seccomp \
        examples-go-linux oci-image verify-oci \
        seccomp-matrix-linux landlock-net-linux bench bench-embed bench-density fmt lint clean bump

help:
	@echo "build        build the zygo binary"
	@echo "test         run every test suite"
	@echo "test-sdk     the Python, Node and Elixir clients, against a stand-in API"
	@echo "test-examples  the n8n runner's script wrapping, run for real in-process"
	@echo "verify-mcp   drive the MCP server over a pipe, as an agent host does"
	@echo "verify-api-linux  the HTTP API end to end, through the Python client"
	@echo "verify-plugin-host  a plugin host on the API alone — the embedder exit criterion"
	@echo "verify-plugin-host-node  the same host from the Node SDK, as an HTTP server"
	@echo "oci-image / verify-oci  the container image, built and run unprivileged"
	@echo "guest-build  the Linux build for the macOS VM, compiled in the VM (no Docker)"
	@echo "vm-build     build the vm-capable binary (libkrun linked in)"
	@echo "vm-kernel    build the guest kernel and check its config"
	@echo "vm-probe     ask whether libkrun links against musl (the vm plan V1)"
	@echo "verify-vm-pi the vm backend on the Pi, compared with ns"
	@echo "vm-use-cases-linux  twenty vm cases that need no booted guest"
	@echo "use-cases-linux  fifty scenarios, by use case rather than by mechanism"
	@echo "check        type-check the workspace"
	@echo "conformance  run the agent protocol suite against both reference agents"
	@echo "check-linux  type-check the Linux-only code from a non-Linux host"
	@echo "test-linux   run the full suite inside a Linux container"
	@echo "lint-linux   clippy against the Linux-only code, inside a container"
	@echo "verify-linux run the ns launcher isolation checks against a real kernel"
	@echo "verify-supervisor-linux  139 end-to-end supervisor lifecycle checks"
	@echo "verify-oom-linux  one request over its memory limit dies alone in a pool"
	@echo "verify-request-end-linux  a request that answered leaves no process, cgroup or directory"
	@echo "repro-blue-green-linux   the one open supervisor question, five times"
	@echo "escape-linux attempt every known escape vector against a real kernel"
	@echo "landlock-net-linux  Landlock's bind/connect rules, on a 6.7+ kernel"
	@echo "verify-deps-linux   a dependency set built from a lockfile, over the API"
	@echo "fuzz-linux   sweep every syscall number against all three seccomp profiles"
	@echo "gvisor-linux the gvisor backend against a real runsc, compared with ns"
	@echo "bench        reproduce every published number on this host"
	@echo "bump VERSION=x.y.z  write a release version everywhere, spec/openapi.json included"
	@echo "bench-embed  the warm fork against a container, one import-heavy script"
	@echo "bench-density  what one more warm script costs this host"
	@echo "bench-record  make bench, kept as JSON in bench/results/"
	@echo "dist-linux   build the static musl binary and check it against N6"
	@echo "verify-login-linux  zygo login against a registry that really refuses people"
	@echo "examples-go-linux   the Go warm-exec example, built and run for real"
	@echo "seccomp-matrix-linux  five reference packages under default and strict"
	@echo "conformance / conformance-node  the agent protocol suite"
	@echo "conformance-node-seccomp  the Node agent with the real kernel filter"
	@echo "verify-shim  the macOS shim, against the Linux VM it manages"
	@echo "verify-shim-concurrency  24 runs at once from a Mac, six rounds, wants 144/144"
	@echo "verify-seccomp-profiles-linux  copy2 and pip --target under every profile; the profiles differ from inside"
	@echo "syscall-tables  regenerate the seccomp syscall number tables"
	@echo "fmt / lint   rustfmt / clippy"
	@echo "docs-site    the book as a website, in target/book (needs mdbook)"
	@echo "deny         advisories, licences and sources of every dependency (cargo-deny)"

build:
	cargo build --release

test: test-rust test-agent test-examples test-sdk

test-rust:
	cargo test --workspace

test-agent:
	python3 -W error::ResourceWarning -m unittest discover -s agents/python
	node --test 'agents/node/*.test.js'

# Examples whose logic can be tested without a kernel or a sandbox. The n8n
# runner's script wrapping is the part a mistake hides best in: the tests run
# the generated scripts (Python in-process, JavaScript under node if present).
test-examples:
	PYTHONPATH=sdk/python/src python3 -W error::ResourceWarning -m unittest discover -s examples/n8n-runner

# The three clients. None needs Linux, a kernel or a sandbox: what is under
# test is the client — the transport, the error mapping, the connection pool.
# A test that needs a real sandbox belongs in the Rust suites.
test-sdk: test-sdk-python test-sdk-node test-sdk-elixir

test-sdk-python:
	cd sdk/python && python3 -W error::ResourceWarning -m unittest discover -s tests

test-sdk-node:
	cd sdk/node && node --test 'test/*.test.js'

# Formatted and warning-free as well as passing, as CI checks it: `mix
# compile` alone would let a warning through that the release build refuses.
# Without Elixir on the machine this says it skipped, loudly, rather than
# failing `make test` for a contributor who never touches the SDK; CI has a
# job that installs Elixir and runs it.
test-sdk-elixir:
	@if ! command -v mix >/dev/null; then \
		echo "test-sdk-elixir: SKIPPED, no \`mix\` on PATH (the suite needs Elixir 1.18+)"; \
	else \
		cd sdk/elixir && mix deps.get --only test >/dev/null && \
		MIX_ENV=test mix format --check-formatted && \
		MIX_ENV=test mix compile --warnings-as-errors && \
		mix test; \
	fi

# `zygo mcp` driven over a pipe, the way an agent host drives it: a real
# handshake, a real tool list, and a tool call that really runs a sandbox.
# Needs a kernel, so it runs in a container.
verify-mcp: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata python:3.12-slim \
		sh /src/tests/linux/verify_mcp.sh

check:
	cargo check --workspace --all-targets

# The protocol conformance suite, against all three reference agents. The claim
# is that the wire is language independent; this is what makes it checkable.
# The `sh` agent needs `jq`; the Node one is skipped where there is no `node`,
# and `make conformance-node` runs it in a container instead.
conformance: build
	./target/release/zygo agent test python3 \
		--script examples/agents/conformance/script.py \
		--script-spawn examples/agents/conformance/spawn.py -- \
		agents/python/zygo_agent.py --fd 3 examples/agents/conformance/handler.py
	@command -v node >/dev/null && \
		./target/release/zygo agent test node \
			--script examples/agents/conformance/script.js \
			--script-spawn examples/agents/conformance/spawn.js -- \
			agents/node/zygo_agent.js examples/agents/conformance/handler.js \
		|| echo "no node on this host - 'make conformance-node' runs it in a container"
	./target/release/zygo agent test /bin/sh -- examples/agents/sh/agent.sh \
		examples/agents/sh/handler.sh

# The Node agent, against the protocol suite. The binary has to be the static
# musl one: the node image's glibc is older than the build image's.
#
# Twice, in both shapes the agent supports. The second run starts it with *no
# handler* — the runtime-pool shape, one warm Node per image and dependency set
# serving whatever script arrives — and sends the same conformance handler as
# every request's script. The two paths through the worker are different
# enough that passing one says little about the other: the pool shape loads
# tenant code in the child, after the fork, under the child filter.
#
# The pool run's proto-1.1 script is the **TypeScript** one, which is where
# `.ts` support is checked end to end: no build step, the digest over the
# source as uploaded, and an `enum` in it so that a runtime which only blanks
# type annotations cannot pass.
conformance-node: tests/linux/bin/zygo-linux-musl
	docker run --rm -v "$(PWD):/src:ro" node:22-slim \
		/src/tests/linux/bin/zygo-linux-musl agent test node \
		--script /src/examples/agents/conformance/script.js \
		--script-spawn /src/examples/agents/conformance/spawn.js -- \
		/src/agents/node/zygo_agent.js /src/examples/agents/conformance/handler.js
	docker run --rm -v "$(PWD):/src:ro" node:22-slim \
		/src/tests/linux/bin/zygo-linux-musl agent test node \
		--pool-script /src/examples/agents/conformance/handler.js \
		--script /src/examples/agents/conformance/script.ts \
		--script-spawn /src/examples/agents/conformance/spawn.js -- \
		/src/agents/node/zygo_agent.js

# The same Node agent with the *kernel* filter rather than Node's permission
# model: `node:22` has a compiler, so the helper object can be built and the
# `seccomp` branch of the agent exercised for real.
conformance-node-seccomp: tests/linux/bin/zygo-linux-musl
	docker run --rm -v "$(PWD):/src:ro" node:22 sh -c '\
		cc -shared -fPIC -O2 -o /tmp/zygo_child_seccomp.so \
			/src/agents/node/zygo_child_seccomp.c && \
		ZYGO_CHILD_SECCOMP_HELPER=/tmp/zygo_child_seccomp.so \
		/src/tests/linux/bin/zygo-linux-musl agent test node \
		--script /src/examples/agents/conformance/script.js \
		--script-spawn /src/examples/agents/conformance/spawn.js -- \
		/src/agents/node/zygo_agent.js /src/examples/agents/conformance/handler.js'

# The static binary the cross-image checks need. `make dist-linux` checks the
# same build against N6; this one keeps it.
#
# `--offline` first, and the network only as a fallback. Every build otherwise
# began with "Updating git repository https://github.com/containers/libkrun" —
# the `[patch]` in the workspace root — which is a fetch of a repository this
# build does not even compile (`vm` is off by default) and which stalled for
# twenty minutes at a time on a slow link. The cargo registry volume already
# has what the lockfile names.
# Phony: the binary has to be rebuilt when the sources change, and make cannot
# see that through a docker build. The target dir and registry are volumes so a
# rebuild is incremental — this one is copied to a real Linux host to test on,
# so it is rebuilt often.
# The same binary, compiled inside the Lima VM that will run it, for a Mac
# with no Docker. First use installs rustup, the musl target and musl-gcc into
# the VM; the target directory is the VM's own, not this checkout's.
.PHONY: guest-build
guest-build:
	limactl shell zygo -- sh tests/linux/build_guest.sh
	@ls -lh tests/linux/bin/zygo-linux-musl

.PHONY: tests/linux/bin/zygo-linux-musl
tests/linux/bin/zygo-linux-musl:
	docker run --rm -v "$(PWD):/w" -w /w \
		-v zygo-musl-target:/target -v zygo-musl-registry:/usr/local/cargo/registry \
		-e CARGO_TARGET_DIR=/target \
		rust:1-alpine sh -c 'apk add --no-cache musl-dev >/dev/null && \
		cargo build --release --locked --offline -p zygo-cli \
		|| cargo build --release --locked -p zygo-cli; \
		mkdir -p /w/tests/linux/bin && cp /target/release/zygo /w/tests/linux/bin/zygo-linux-musl'

# The container image: the static binary, `pasta`, `nft`, `tc` and
# `newuidmap`, a non-root user and `zygo api` as the entrypoint.
#
# The binary is the one `tests/linux/bin/zygo-linux-musl` built rather than a second
# compile inside Docker: an image whose contents differ from what the size and
# static-linking checks were run against is an image nobody checked.
oci-image: tests/linux/bin/zygo-linux-musl
	cp tests/linux/bin/zygo-linux-musl packaging/oci/zygo
	docker build -f packaging/oci/Dockerfile -t $(OCI_IMAGE) packaging/oci

OCI_IMAGE ?= zygo:local

# And the same image, run: a sandbox inside a container with no privileges.
verify-oci: oci-image
	OCI_IMAGE=$(OCI_IMAGE) sh tests/linux/verify_oci.sh

# The Go warm-exec example, built in a Go container and then run for real:
# `zygo up` on alpine, `zygo exec` through the CLI.
examples-go-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm -v "$(PWD)/examples/warm-exec/go:/w" -w /w -e CGO_ENABLED=0 \
		golang:1.23-alpine sh -c 'mkdir -p bin && go build -o bin/parse .'
	docker run --rm --privileged -v "$(PWD):/src:ro" python:3.12-slim \
		sh /src/tests/linux/verify_examples.sh

# The `ns` backend, the cgroup hierarchy and the doctor probes are all behind
# `#[cfg(target_os = "linux")]`, so a macOS `cargo check` never sees them.
# `zygo login` against a registry that really refuses people.
#
# Two containers: a `registry:2` with htpasswd authentication, and the suite
# sharing its network namespace so the registry is at `127.0.0.1:5000` — one
# of the names Zygo reaches over plain HTTP. Nothing here needs a sandbox, so
# it needs no privileges either.
verify-login-linux: tests/linux/bin/zygo-linux-musl
	@mkdir -p /tmp/zygo-reg-auth
	@docker run --rm httpd:2 htpasswd -Bbn zygotest s3cret > /tmp/zygo-reg-auth/htpasswd
	@docker rm -f zygo-reg >/dev/null 2>&1 || true
	@docker run -d --name zygo-reg -v /tmp/zygo-reg-auth:/auth \
		-e REGISTRY_AUTH=htpasswd -e REGISTRY_AUTH_HTPASSWD_REALM=zygo \
		-e REGISTRY_AUTH_HTPASSWD_PATH=/auth/htpasswd registry:2 >/dev/null
	@tests/linux/wait_for_registry.sh
	@set +e; \
		docker run --rm --network container:zygo-reg -v "$(PWD):/src:ro" \
			python:3.12-slim sh /src/tests/linux/verify_login.sh; \
		status=$$?; \
		docker rm -f zygo-reg >/dev/null 2>&1; \
		exit $$status

# The macOS shim: a real Lima VM, a real Linux kernel, from this Mac. Skips
# itself anywhere else, and where `limactl` is not installed.
verify-shim: build
	sh tests/linux/verify_shim.sh

# Z-2 of the first adoption report: 24 `zygo run`s at once, six rounds, from
# a Mac. Wants 144/144; the baseline before the fix was about 7 failures.
verify-shim-concurrency: build
	sh tests/linux/verify_shim_concurrency.sh

# Type-checking against a Linux target does, without needing a Linux host.
# `--no-default-features` drops the registry client, whose TLS stack needs a
# cross C toolchain that is not worth installing for a type check.
check-linux:
	rustup target add aarch64-unknown-linux-musl
	cargo check -p zygo-core --no-default-features --target aarch64-unknown-linux-musl

# Behaviour that only a Linux kernel can show — namespaces, cgroups, seccomp —
# is tested in a container. Privileged because the sandbox tests need to create
# namespaces and write cgroup limits.
test-linux:
	docker run --rm --privileged \
		-v "$(PWD):/src" -w /src \
		-e CARGO_TARGET_DIR=/tmp/target \
		rust:1.90 \
		sh -c "cargo test --workspace && python3 -m unittest discover -s agents/python"

# clippy and rustdoc against the Linux-only code — the `ns` backend, the
# launcher, the network — which a Mac never compiles. Most `unsafe` sites live there, so
# this is where `undocumented_unsafe_blocks` is really enforced; CI's Linux
# job runs the same command. The image has no clippy, so it is added first.
lint-linux:
	docker run --rm \
		-v "$(PWD):/src" -w /src \
		-e CARGO_TARGET_DIR=/tmp/target \
		rust:1.90 \
		sh -c "rustup component add clippy >/dev/null && \
		cargo clippy --workspace --all-targets -- -D warnings && \
		RUSTDOCFLAGS='-D warnings' cargo doc --workspace --no-deps"

# The `ns` launcher can only be exercised on Linux. Runs the isolation and
# limit checks against a real kernel.
# `-t` allocates a terminal, without which the TIOCSTI check cannot run.
verify-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm -t --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata python:3.12-slim \
		sh /src/tests/linux/verify_launcher.sh

# What the first adoption report found about seccomp, attempted on a kernel:
# `shutil.copy2` and `pip install --target` across a mount under every
# profile (Z-1), the profiles observably different from inside a sandbox,
# and `--seccomp` visible in `--dry-run` (Z-3). Needs the network for the
# `pip` half, which skips without it.
verify-seccomp-profiles-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-seccomp -e ZYGO_VERIFY_OUT=/tmp/zverify-out \
		python:3.12-slim \
		sh /src/tests/linux/verify_seccomp_profiles.sh

# End-to-end supervisor lifecycle: serve, exec, ps, backpressure, stop.
#
# Separate from verify-linux because it is the only suite where the client
# process exits between steps, which is what exposes failures that live in the
# supervisor's threading rather than in the sandbox.
verify-oom-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		python:3.12-slim \
		sh /src/tests/linux/verify_oom_containment.sh

# A request that has answered is over: what its handler left running is
# killed, and an answer the supervisor cannot take fails nobody else.
verify-request-end-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		python:3.12-slim \
		sh /src/tests/linux/verify_request_end.sh

verify-supervisor-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		python:3.12-slim \
		sh /src/tests/linux/verify_supervisor.sh

# The one open supervisor question, on its own: a request queued behind a
# function being replaced. `verify-supervisor-linux` checks it once inside a
# thirty-five minute run and it failed once on a Raspberry Pi; this runs only
# that scenario, five times, and prints the timings of each.
repro-blue-green-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-bluegreen python:3.12-slim \
		sh /src/tests/linux/repro_blue_green.sh

# The HTTP API end to end, driven by the Python client that ships with it:
# client -> unix socket -> `zygo api` -> the supervisor -> a real sandbox. The
# unit tests on either side of that line cannot reach it.
# ZYGO_ALLOW_SHARED_UID: root in this container has no subordinate uid range,
# and `POST /tenants` refuses such a host unless told to. The suite is about the
# API's tenant logic, not uid separation; without it, it stops at the first
# tenant. CI's unprivileged run sets it for the same reason.
verify-api-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-api -e ZYGO_ALLOW_SHARED_UID=1 python:3.12-slim \
		sh /src/tests/linux/verify_api.sh

# The embedder API's exit criterion: a plugin host on the API alone. If it
# needs a spec file or a file on the Zygo host, the API is missing a route.
verify-plugin-host: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-plugin python:3.12-slim \
		sh /src/tests/linux/verify_plugin_host.sh

# The same claim from the Node SDK, as an HTTP server of its own: a customer's
# routes in front, one operator client and `forTenant` behind.
verify-plugin-host-node: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-plugin-node node:22-slim \
		sh /src/tests/linux/verify_plugin_host_node.sh

# V1, the question the whole `vm` plan rests on: does libkrun build and link
# against musl? `dist-linux` ships one static binary under 15 MB, and if the
# answer is no the vm-capable build is a separate glibc target and the README
# has to say so. The probe reports rather than fails — either answer is the
# deliverable.
vm-build: tests/linux/bin/zygo-linux-musl-vm

# The vm-capable binary: `zygo` with `--features vm`, built natively on musl in
# the same container `make tests/linux/bin/zygo-linux-musl` uses.
#
# Natively, and that is not incidental. A cross-check from a Mac to
# `aarch64-unknown-linux-musl` fails inside libkrun's virtiofs passthrough on
# `libc::statx`, and the same source built natively does not: with `--target`,
# cargo keeps host and target feature resolution apart, and what the native
# build gets from that unification the cross-build does not. The container is
# the host, so the question does not arise.
.PHONY: tests/linux/bin/zygo-linux-musl-vm
tests/linux/bin/zygo-linux-musl-vm: vm-builder
	docker run --rm -v "$(PWD):/w" -w /w \
		-v zygo-musl-target-vm:/target -v zygo-musl-registry:/usr/local/cargo/registry \
		-e CARGO_TARGET_DIR=/target \
		zygo-vm-build sh -c 'cargo build --release -p zygo-cli --features zygo-core/vm && \
		mkdir -p /w/tests/linux/bin && cp /target/release/zygo /w/tests/linux/bin/zygo-linux-musl-vm'
	@file tests/linux/bin/zygo-linux-musl-vm 2>/dev/null || true
	@ls -lh tests/linux/bin/zygo-linux-musl-vm

.PHONY: vm-builder
vm-builder:
	docker build -f tests/linux/Dockerfile.vm -t zygo-vm-build tests/linux/

# The guest kernel: built once, extracted, and its config checked against what
# a Zygo guest needs. The output is what `zygo backend install vm` will
# download, and the digest to pin it by.
vm-kernel: vm-builder
	@mkdir -p tests/linux/bin/vm-out
	@set +e; \
		docker run --rm -v "$(PWD)/tests/linux/bin/vm-out:/out" --entrypoint sh \
			zygo-vm-build /build/vm_kernel.sh > tests/linux/bin/vm-out/kernel.log 2>&1; \
		status=$$?; \
		tail -40 tests/linux/bin/vm-out/kernel.log; \
		exit $$status
	@echo ""
	@echo "the image is in tests/linux/bin/vm-out/Image"

# The V1 probe: libkrun on its own, with a verdict. Kept because the answer is
# a record, and because it is where a newer libkrun gets asked the same
# question.
vm-probe: vm-builder
	@mkdir -p tests/linux/bin/vm-out
	@set +e; \
		docker run --rm --entrypoint /build/vm_build_probe.sh \
			-v "$(PWD)/tests/linux/bin/vm-out:/out" zygo-vm-build > tests/linux/bin/vm-out/v1-probe.log 2>&1; \
		status=$$?; \
		cat tests/linux/bin/vm-out/v1-probe.log; \
		exit $$status
	@echo ""
	@echo "the log is in tests/linux/bin/vm-out/v1-probe.log"

# The `vm` backend on a real KVM, compared with `ns`. Says so rather than
# reporting a pass on a host where no guest ran — see V11.
verify-vm-pi: tests/linux/bin/zygo-linux-musl-vm
	@sh tests/linux/vm_pi.sh

# Twenty use cases for the `vm` backend that do not need the guest to boot:
# what it refuses, what it resolves, what `doctor` says, and what is left
# behind when a guest never comes up. `verify_vm.sh` is the other half — the
# one that needs a working guest — and this is the half that runs today.
vm-use-cases-linux: tests/linux/bin/zygo-linux-musl-vm tests/linux/bin/zygo-linux-musl
	@sh tests/linux/vm_use_cases.sh

# Fifty scenarios organised by who is asking rather than by mechanism: an
# agent tool runner, a platform embedder, multi-tenant functions, untrusted
# file parsing, a home lab, an online judge, security isolation. The class of
# bug it finds is the one where every part works and the combination does not.
# `passt` and `nftables` are installed on purpose: without them the three
# network scenarios skip, and a suite that skips the positive control cannot
# say whether the egress refusals mean anything. `file` is for the
# static-binary check. The Raspberry Pi has all three and confines `pasta`
# with AppArmor instead, so the two hosts test different halves.
use-cases-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-usecases python:3.12-slim \
		sh -c 'apt-get -qq update >/dev/null 2>&1 && \
		apt-get -qq install -y passt nftables file >/dev/null 2>&1; \
		sh /src/tests/linux/use_cases.sh' 

# Known escape vectors (docs/book/23-security.md), each actually attempted.
escape-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata python:3.12-slim \
		sh /src/tests/linux/escape_suite.sh

# The `gvisor` backend against a real `runsc`, including the same command run
# on `ns` and on `gvisor` for comparison (requirement N8). The data directory
# is a volume so the 114 MB runtime is downloaded once, not once per run.
gvisor-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-v zygo-gvisor-data:/data -e ZYGO_DATA_HOME=/data python:3.12-slim \
		sh /src/tests/linux/verify_gvisor.sh

# Landlock's network rules, which need ABI v4 (kernel 6.7). The container
# shares the host kernel, so this only runs where the *host* is new enough —
# it says so and passes otherwise. CI runs it on ubuntu-24.04, which is 6.8.
# Dependency sets over the API, built for real. Needs `passt` and `nftables`,
# because the build sandbox reaches the package registries through
# `network = "egress"` and nothing else — a lockfile arrives from whoever holds
# a token, and installing a package runs that package's code. Its own target
# rather than part of `verify-api-linux` for that reason: the rest of that
# suite needs no network at all.
verify-deps-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-deps python:3.12-slim \
		sh -c 'apt-get -qq update >/dev/null 2>&1 && \
		apt-get -qq install -y passt nftables >/dev/null 2>&1; \
		sh /src/tests/linux/deps_probe.sh'

landlock-net-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-landlock python:3.12-slim \
		sh -c 'apt-get -qq update >/dev/null 2>&1 && \
		apt-get -qq install -y passt nftables >/dev/null 2>&1; \
		sh /src/tests/linux/verify_landlock_net.sh'

# The escape suite attempts the vectors somebody thought of; this attempts
# every syscall number the architecture has, against all three profiles, and
# compares what the kernel answered. `bash` because the comparisons use
# process substitution.
fuzz-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata python:3.12-slim \
		sh -c 'apt-get -qq update >/dev/null 2>&1 && apt-get -qq install -y bash >/dev/null 2>&1; bash /src/tests/linux/fuzz_syscalls.sh'

# Regenerate crates/zygo-core/src/backend/ns/syscalls.rs.
#
# The numbers come from each architecture's own <sys/syscall.h>, compiled rather
# than preprocessed so arm64's __NR3264_* aliases resolve. Run this after adding
# a syscall to any profile in seccomp.rs — a name with no number is silently
# dropped from the filter.
syscall-tables:
	python3 tools/gen_syscall_tables.py

# The embedder's benchmark: one import-heavy script through the warm fork, a
# one-shot sandbox and a container, on one host. The docker socket is mounted
# so `docker run` from inside starts a sibling on the same kernel — a
# comparison across two VMs would not be one.
#
# `kern` is not downloaded by this target. Point ZYGO_BENCH_KERN at a binary
# you fetched yourself to add the column — the path is read inside the
# container, so it has to be under the checkout or another mounted directory.
bench-embed: tests/linux/bin/zygo-linux-musl
	@mkdir -p /tmp/zygo-bench-embed
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-v /var/run/docker.sock:/var/run/docker.sock \
		-v /tmp/zygo-bench-embed:/work \
		-e ZYGO_DATA_HOME=/tmp/zdata-embed -e ZYGO_BENCH_KERN \
		-e WORK_DIR=/work -e ZYGO_BENCH_HOST_DIR=/tmp/zygo-bench-embed \
		python:3.12-slim sh /src/tests/linux/bench_embed.sh $(ARGS)

# What one more warm script costs this host. The number an embedder with ten
# thousand scripts asks first, and the one Phase 1 of the embedded-runtime
# roadmap (docs/book/adr/0001-embedded-runtime.md) is meant to change.
#
#   ARGS="--scripts 32"            a zygote per script, the Phase 0 shape
#   ARGS="--pool --scripts 1000"   one runtime pool, the Phase 1 shape, with
#                                  a warm function as the control
bench-density: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-density python:3.12-slim \
		sh /src/tests/linux/bench_density.sh $(ARGS)

# Every number in the README and docs/book/25-performance.md, reproduced on this
# host, with the host printed. Privileged because it starts real sandboxes;
# the container is the machine the numbers will be about, which on Docker
# Desktop is a VM and will say so.
#
# It exits 2 rather than 0 or 1 when the machine was throttled or busy while it
# ran: those numbers are not a verdict and the exit code says which kind of
# non-zero it is.
bench: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" \
		-e ZYGO_DATA_HOME=/tmp/zdata-bench python:3.12-slim \
		sh /src/tests/linux/bench_all.sh

# `make bench`, and the warm path's phases with and without a per-request
# cgroup, kept as JSON in bench/results/<date>-<kernel>-<arch>/ — the raw
# record behind docs/book/25-performance.md. A missed budget is recorded too.
bench-record: tests/linux/bin/zygo-linux-musl
	@mkdir -p bench/results
	docker run --rm --privileged -v "$(PWD):/src:ro" -v "$(PWD)/bench/results:/out" \
		-e ZYGO_DATA_HOME=/tmp/zdata-bench python:3.12-slim sh -c '\
		dir=/out/$$(date +%Y-%m-%d)-$$(uname -r | cut -d- -f1)-$$(uname -m); mkdir -p $$dir; \
		sh /src/tests/linux/bench_all.sh --json | sed -n "/^{/,\$$p" > $$dir/all.json; \
		. /src/tests/linux/cgroup_harness.sh >/dev/null; zygo=/src/tests/linux/bin/zygo-linux-musl; \
		$$zygo bench warm --n 3000 --rate 250 --json > $$dir/warm.json; \
		$$zygo bench warm --n 3000 --rate 250 --no-cgroup --json > $$dir/warm-no-cgroup.json; \
		echo "recorded in bench/results/$${dir#/out/}; add a line for it to bench/README.md"'

# Requirement N6: one static binary, no runtime dependencies, small enough to
# `curl | sh`. Fails if it stops being static or grows past the budget.
dist-linux:
	docker run --rm -v "$(PWD):/src" -w /src -e CARGO_TARGET_DIR=/tmp/target \
		rust:1-alpine sh -c '\
		apk add --no-cache musl-dev file >/dev/null && \
		cargo build --release && \
		sh /src/tests/linux/check_dist.sh /tmp/target/release/zygo'

fmt:
	cargo fmt --all

bump:
	sh tools/bump_version.sh "$(VERSION)"

lint:
	cargo fmt --all -- --check
	cargo clippy --workspace --all-targets -- -D warnings
	RUSTDOCFLAGS="-D warnings" cargo doc --workspace --no-deps
	python3 docs/nav.py --check
	@for f in LICENSE NOTICE; do for d in sdk/python sdk/node sdk/elixir; do \
		cmp -s $$f $$d/$$f || { echo "$$d/$$f differs from $$f"; exit 1; }; \
	done; done
	@missing=$$(git ls-files '*.rs' '*.py' '*.sh' '*.js' '*.mjs' '*.ts' '*.c' '*.go' '*.ex' '*.exs' \
		| xargs grep -L 'SPDX-License-Identifier: Apache-2.0'); \
	if [ -n "$$missing" ]; then \
		echo "no SPDX-License-Identifier line in:"; echo "$$missing"; exit 1; \
	fi

# The dependency tree against RustSec advisories and the licence and source
# policy in deny.toml. CI pins the version; locally, `cargo install cargo-deny`.
.PHONY: deny
deny:
	cargo deny --locked check

# The book as a website, in target/book: docs/site.py stages the pages with
# the links mdBook needs, then mdBook builds them. Needs `mdbook` on PATH.
.PHONY: docs-site
docs-site:
	python3 docs/site.py
	mdbook build

# The previous / contents / next links at the foot of every book page,
# rebuilt from the reading order in docs/SUMMARY.md.
.PHONY: docs-nav
docs-nav:
	python3 docs/nav.py

clean:
	cargo clean

# The `strict` seccomp profile against real packages: requests, httpx,
# pydantic, numpy, pandas, Pillow and sqlite3 in one venv, then the same two
# profiles against Node — worker threads, the standard library, and a handler
# that starts a program. The output is the compatibility matrix in
# docs/book/24-seccomp-profiles.md.
#
# Two containers because they are two images. The Node half is the one that
# found `socketpair` missing from `strict`.
seccomp-matrix-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" python:3.12-slim \
		sh /src/tests/linux/seccomp_matrix.sh
	docker run --rm --privileged -v "$(PWD):/src:ro" python:3.12-slim \
		sh /src/tests/linux/seccomp_matrix_node.sh

# Popular PyPI packages imported in a zygote and forked under load: hangs,
# disagreeing children, shared randomness, leaked state, the spawn fallback.
# The data home is a volume, so venvs are built once. `PACKAGES=a,b` narrows
# it; `HEAVY=1` adds torch.
fork-sweep-linux: tests/linux/bin/zygo-linux-musl
	docker run --rm --privileged -v "$(PWD):/src:ro" -v zygo-sweep-data:/zdata \
		-v "$(PWD)/mhmt:/out" -e REPORT=/out/fork_sweep.json \
		-e PACKAGES -e HEAVY -e REQUESTS -e PARALLEL python:3.12-slim \
		sh -c 'apt-get -qq update >/dev/null 2>&1 && \
		apt-get -qq install -y passt nftables >/dev/null 2>&1; \
		sh /src/tests/linux/fork_sweep.sh'
