# The Emacs release to run, e.g. 30.2 or 31.1, or master, see the Dockerfile.
EMACS ?= 31.1
# For master, the commit to build.  Left empty, a cached image is reused;
# EMACS_COMMIT=latest builds master's newest commit, as CI does.
ifeq ($(EMACS_COMMIT),latest)
  override EMACS_COMMIT := $(shell git ls-remote https://github.com/emacs-mirror/emacs.git refs/heads/master | cut -f1)
endif
IMAGE := eglot-csharp-test:emacs-$(EMACS)
CSHARP_LS_IMAGE := eglot-csharp-csharp-ls:emacs-$(EMACS)
ROSLYN_IMAGE := eglot-csharp-roslyn:emacs-$(EMACS)

DOCKER := $(shell command -v docker 2>/dev/null || command -v podman 2>/dev/null)
ifeq ($(DOCKER),)
  $(error Neither docker nor podman found on PATH)
endif

RUN = $(DOCKER) run --rm -v "$(CURDIR)":/src -w /src $(IMAGE)

.PHONY: ci image deps clean compile lint test csharp-ls-image roslyn-image \
	integration-csharp-ls integration-roslyn integration \
	melpazoid melpazoid-prepare melpazoid-image melpazoid-check

# Build the image and install the dependencies, then run compile, lint and
# test in parallel, as they are independent.  compile, lint and test can
# also run on their own once ci has run.
ci: clean
	$(MAKE) image
	$(MAKE) deps
	$(MAKE) -j3 compile lint test

image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --build-arg EMACS_COMMIT=$(EMACS_COMMIT) --target test -t $(IMAGE) .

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

CSHARP_LS_TESTS := test/eglot-csharp-csharp-ls-integration-tests.el
ROSLYN_TESTS := test/eglot-csharp-roslyn-integration-tests.el

# The image above plus the .NET SDK and each server.
csharp-ls-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --build-arg EMACS_COMMIT=$(EMACS_COMMIT) --target csharp-ls -t $(CSHARP_LS_IMAGE) .

roslyn-image:
	$(DOCKER) build --build-arg EMACS=$(EMACS) --build-arg EMACS_COMMIT=$(EMACS_COMMIT) --target roslyn -t $(ROSLYN_IMAGE) .

# The integration tests, against real servers.  Slow, so not part of ci;
# each needs its image built first.
integration-csharp-ls:
	$(call ITEST,$(CSHARP_LS_IMAGE),$(CSHARP_LS_TESTS))

integration-roslyn:
	$(call ITEST,$(ROSLYN_IMAGE),$(ROSLYN_TESTS))

# Both suites, each in its own image; -k runs the second if the first fails.
integration:
	$(MAKE) -k integration-csharp-ls integration-roslyn

# melpazoid, as MELPA's reviewers run it on a submission, in two
# containers, so it does not run on the host.  Slow, so not part of ci;
# needs the image built first.  First its checks of the recipe and the
# package: tools/melpazoid.py runs melpazoid.py in our image, given a copy
# of what MELPA packages, up to where melpazoid would build its own image.
# It exits 0 on what it only reports, so any "━" section, which it prints
# for each check that found something, fails here too.  Then the
# byte-compile, checkdoc and package-lint in melpazoid's own image, built
# with melpazoid's Makefile from a copy of its checkout with the files the
# first step wrote.  Reports land in .ci/melpazoid-*.txt.
MELPAZOID_COMMIT := fcf5d883c6ced74ba16963d48c9e9e0bf0a1ff37
MELPAZOID_RECIPE := (eglot-csharp :fetcher github :repo "razzmatazz/eglot-csharp")
MELPAZOID_MAKE = MAKEFLAGS= MFLAGS= $(MAKE) -s -C .ci/melpazoid-build DOCKER="$(DOCKER)"

melpazoid:
	@$(MAKE) -s melpazoid-prepare && $(MAKE) -s melpazoid-image && $(MAKE) -s melpazoid-check

melpazoid-prepare:
	@mkdir -p .ci/melpazoid
	@$(DOCKER) run --rm -v "$(CURDIR)/.ci/melpazoid:/melpazoid" -w /melpazoid $(IMAGE) \
	  sh -c 'if [ ! -d .git ]; then git clone -q https://github.com/riscy/melpazoid .; fi; \
	    git cat-file -e $(MELPAZOID_COMMIT) 2>/dev/null || git fetch -q origin; \
	    git checkout -q $(MELPAZOID_COMMIT)'
	@rm -rf .ci/melpazoid-src .ci/melpazoid-out .ci/melpazoid-build
	@mkdir -p .ci/melpazoid-src/eglot-csharp .ci/melpazoid-out
	@cp -p eglot-csharp.el LICENSE .ci/melpazoid-src/eglot-csharp
	@$(DOCKER) run --rm \
	  -v "$(CURDIR)/.ci/melpazoid:/melpazoid:ro" \
	  -v "$(CURDIR)/.ci/melpazoid-src/eglot-csharp:/eglot-csharp:ro" \
	  -v "$(CURDIR)/tools/melpazoid.py:/melpazoid-checks.py:ro" \
	  -v "$(CURDIR)/.ci/melpazoid-out:/out" -w /out \
	  -e RECIPE='$(MELPAZOID_RECIPE)' -e LOCAL_REPO=/eglot-csharp -e WARN_IS_ERROR=true -e NO_COLOR=1 \
	  $(IMAGE) python3 -I /melpazoid-checks.py /melpazoid > .ci/melpazoid-report.txt 2>&1; \
	  status=$$?; cat .ci/melpazoid-report.txt; \
	  if [ $$status != 0 ] || grep -q '^━ ' .ci/melpazoid-report.txt; then \
	    echo "melpazoid: found something, see above"; exit 1; fi
	@cp -a .ci/melpazoid .ci/melpazoid-build && rm -rf .ci/melpazoid-build/pkg && \
	  cp -a .ci/melpazoid-out/. .ci/melpazoid-build

# Its build's log shows only when the build fails.
melpazoid-image:
	@$(MELPAZOID_MAKE) image > .ci/melpazoid-image.txt 2>&1 || \
	  { cat .ci/melpazoid-image.txt; echo "melpazoid: its image failed to build, see above"; exit 1; }

# As melpazoid's `make test', without building its image again.
melpazoid-check:
	@$(DOCKER) run --rm --network=none --cap-drop all --security-opt=no-new-privileges \
	  --pids-limit=50 melpazoid > .ci/melpazoid-test.txt 2>&1; cat .ci/melpazoid-test.txt; \
	  if grep -q '^━ ' .ci/melpazoid-test.txt; then \
	    echo "melpazoid: found something, see above"; exit 1; fi
