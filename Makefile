# The Emacs release to run, e.g. 30.2 or 31.1, see the Dockerfile.
EMACS ?= 31.1
IMAGE := eglot-csharp-test:emacs-$(EMACS)
INTEGRATION_IMAGE := eglot-csharp-integration:emacs-$(EMACS)
ROSLYN_IMAGE := eglot-csharp-roslyn:emacs-$(EMACS)

DOCKER := $(shell command -v docker 2>/dev/null || command -v podman 2>/dev/null)
ifeq ($(DOCKER),)
  $(error Neither docker nor podman found on PATH)
endif

RUN = $(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(IMAGE)

.PHONY: ci image deps clean compile lint test integration-image integration \
	roslyn-image integration-roslyn

# Build the image and install the dependencies, then run compile, lint and
# test in parallel, as they are independent.  compile, lint and test can
# also run on their own once ci has run.
ci: clean
	$(MAKE) image
	$(MAKE) deps
	$(MAKE) -j3 compile lint test

image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --target test -t $(IMAGE) .

deps:
	$(RUN) eask install-deps --dev

clean:
	find . -maxdepth 1 -name '*.elc' -delete

# Compile a copy, so the .elc files do not land next to the sources while
# lint and test run alongside.
compile:
	$(RUN) sh -c "cp -a /src /tmp/build && cd /tmp/build && eask compile --strict"

# checkdoc only prints its findings, so fail on any FILE:LINE: message.
lint:
	$(RUN) sh -c 'eask lint checkdoc 2>&1 | tee /tmp/checkdoc.log && ! grep -E "\.el:[0-9]+: " /tmp/checkdoc.log > /dev/null && eask lint package'

test:
	$(RUN) eask test ert test/eglot-csharp-tests.el

# The image above plus the .NET SDK and csharp-ls, for integration.
integration-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --target integration -t $(INTEGRATION_IMAGE) .

# Run test/eglot-csharp-integration-tests.el against a real csharp-ls.  Slow,
# so not part of ci; needs integration-image built first.
integration:
	$(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(INTEGRATION_IMAGE) \
	  sh -c "eask install-deps --dev && eask test ert test/eglot-csharp-integration-tests.el"

# The integration image plus Roslyn's language server, for integration-roslyn.
roslyn-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --target roslyn -t $(ROSLYN_IMAGE) .

# Run test/eglot-csharp-roslyn-integration-tests.el against a real Roslyn.
# Slow, so not part of ci; needs roslyn-image built first.
integration-roslyn:
	$(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(ROSLYN_IMAGE) \
	  sh -c "eask install-deps --dev && eask test ert test/eglot-csharp-roslyn-integration-tests.el"
