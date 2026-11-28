.DEFAULT_GOAL := build

# Preserve the requested order for commands such as `make clean verify`.
ifneq ($(word 2,$(MAKECMDGOALS)),)
.NOTPARALLEL:
endif

HOST_OS := $(shell uname -s)
CARGO ?= cargo
RUST_TEST_ARGS ?=
RUST_CARGO := "$(CARGO)"
ifeq ($(HOST_OS),Darwin)
RUST_CARGO := CARGO="$(CARGO)" ./macos/build.sh cargo
endif

.PHONY: build release debug run rebuild test test-rust check fmt clean help

build: release

rebuild: clean
	$(MAKE) build

test: test-rust

test-rust:
	$(RUST_CARGO) test --locked --all-features -- $(RUST_TEST_ARGS)

check:
	"$(CARGO)" fmt --all --check
	$(RUST_CARGO) check --locked --all-features
ifeq ($(HOST_OS),Darwin)
	for script in ./macos/build*.sh; do /bin/bash -n "$$script" || exit; done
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
release:
	"$(CARGO)" build --locked --release

debug:
	"$(CARGO)" build --locked

run:
	"$(CARGO)" run --locked --release

clean:
	"$(CARGO)" clean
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
	    'make check            Check Rust formatting and compilation' \
	    'make fmt              Format Rust code' \
	    'make clean            Remove build caches' \
	    'make help             List available targets'
ifeq ($(HOST_OS),Darwin)
	@printf '%s\n' \
	    'make test-macos       Run the native Swift test suite' \
	    'make verify           Verify the packaged app signature' \
	    'On macOS, make clean keeps the packaged app.'
endif
