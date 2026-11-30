# The Emacs release to run, e.g. 30.2 or 31.1, see the Dockerfile.
EMACS ?= 31.1
IMAGE := eglot-csharp-test:emacs-$(EMACS)
CSHARP_LS_IMAGE := eglot-csharp-csharp-ls:emacs-$(EMACS)
ROSLYN_IMAGE := eglot-csharp-roslyn:emacs-$(EMACS)

DOCKER := $(shell command -v docker 2>/dev/null || command -v podman 2>/dev/null)
ifeq ($(DOCKER),)
  $(error Neither docker nor podman found on PATH)
endif

RUN = $(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(IMAGE)

.PHONY: ci image deps clean compile lint test csharp-ls-image roslyn-image \
	integration-csharp-ls integration-roslyn integration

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

# Run the given test files in the given image, each in its own Emacs (see
# test/eglot-csharp-itest-common.el), failing if any fails, e.g.
# $(call ITEST,$(ROSLYN_IMAGE),test/a.el test/b.el).
ITEST = $(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(1) \
	  sh -c 'eask install-deps --dev && s=0 && \
	         for f in $(2); do eask test ert $$f || s=1; done; exit $$s'

CSHARP_LS_TESTS := test/eglot-csharp-integration-tests.el
ROSLYN_TESTS := test/eglot-csharp-roslyn-integration-tests.el

# The image above plus the .NET SDK and csharp-ls.
csharp-ls-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --target csharp-ls -t $(CSHARP_LS_IMAGE) .

# The csharp-ls image plus Roslyn's language server; it runs either suite.
roslyn-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --target roslyn -t $(ROSLYN_IMAGE) .

# The integration tests, against real servers.  Slow, so not part of ci;
# each needs its image built first.
integration-csharp-ls:
	$(call ITEST,$(CSHARP_LS_IMAGE),$(CSHARP_LS_TESTS))

integration-roslyn:
	$(call ITEST,$(ROSLYN_IMAGE),$(ROSLYN_TESTS))

# Both suites, in the Roslyn image.
integration:
	$(call ITEST,$(ROSLYN_IMAGE),$(CSHARP_LS_TESTS) $(ROSLYN_TESTS))
