.DEFAULT_GOAL := build

# Preserve the requested order for commands such as `make clean verify`.
ifneq ($(word 2,$(MAKECMDGOALS)),)
.NOTPARALLEL:
endif

HOST_OS := $(shell uname -s)
CARGO ?= cargo
SWIFT ?= swift
RUST_TEST_ARGS ?=
RUST_CARGO := "$(CARGO)"
ifeq ($(HOST_OS),Darwin)
RUST_CARGO := CARGO="$(CARGO)" ./macos/build.sh cargo
endif

.PHONY: build release debug run rebuild test test-rust test-shared check fmt clean help

build: release

rebuild: clean
	$(MAKE) build

test: test-rust test-shared

test-rust:
	$(RUST_CARGO) test --locked --all-features -- $(RUST_TEST_ARGS)

test-shared:
	"$(SWIFT)" test --package-path shared-swift --scratch-path target/shared-swift-tests

check:
	"$(CARGO)" fmt --all --check
	$(RUST_CARGO) check --locked --all-features
	for script in ./macos/build*.sh ./.github/scripts/*.sh; do /bin/bash -n "$$script" || exit; done
	for script in ./install.sh ./linux/build.sh ./linux/run ./linux/hdelta ./tests/*.sh; do /bin/sh -n "$$script" || exit; done
ifeq ($(HOST_OS),Linux)
	CARGO="$(CARGO)" HDIFF_SWIFT="$(SWIFT)" ./linux/build.sh debug
	./target/debug/hdiff --check
endif

fmt:
	"$(CARGO)" fmt --all

ifeq ($(HOST_OS),Darwin)
.PHONY: test-macos verify

MACOS_BUNDLE := target/macos/hdiff.app
MACOS_BUILD := CARGO="$(CARGO)" ./macos/build.sh

release debug clean:
	$(MACOS_BUILD) $@

run: build
	open "$(MACOS_BUNDLE)"

test: test-macos

test-macos:
	$(MACOS_BUILD) test

verify:
	/usr/bin/codesign --verify --deep --strict --verbose=1 "$(MACOS_BUNDLE)"
else ifeq ($(HOST_OS),Linux)
.PHONY: test-linux smoke-linux
test: test-linux

test-linux:
	CARGO="$(CARGO)" HDIFF_SWIFT="$(SWIFT)" ./linux/build.sh test

smoke-linux: debug
	./tests/linux-smoke.sh

release debug:
	CARGO="$(CARGO)" HDIFF_SWIFT="$(SWIFT)" ./linux/build.sh $@

run: release
	./target/release/hdiff

clean:
	"$(CARGO)" clean
	rm -rf target/linux-swift target/linux-core target/shared-swift-tests
else
$(error hdiff builds on macOS and Linux. Detected $(HOST_OS))
endif

help:
	@printf '%s\n' \
	    'make [build|release]  Build the release app (default)' \
	    'make debug            Build the debug app' \
	    'make run              Build and launch the release app' \
	    'make rebuild          Clear build caches and build a release' \
	    'make test             Run tests for this platform' \
	    'make test-rust        Run the Rust test suite' \
	    'make test-shared      Run the shared Swift text-filter tests' \
	    'make check            Check formatting, scripts, and compilation' \
	    'make fmt              Format Rust code' \
	    'make clean            Remove build caches' \
	    'make help             List available targets'
ifeq ($(HOST_OS),Darwin)
	@printf '%s\n' \
	    'make test-macos       Run the native Swift test suite' \
	    'make verify           Verify the packaged app signature' \
	    'On macOS, make clean keeps the packaged app.'
else ifeq ($(HOST_OS),Linux)
	@printf '%s\n' \
	    'make test-linux       Run the Linux Swift tests without a display' \
	    'make smoke-linux      Test the GTK app on an isolated X11 desktop'
endif
