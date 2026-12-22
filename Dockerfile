# EMACS is the GNU release to build, e.g. 30.2 or 31.1, or master for the
# development branch.  Ubuntu 26.04 packages only Emacs 30, so every
# version is built the same way.
ARG EMACS=31.1

FROM ubuntu:26.04 AS build

ARG EMACS

# GnuTLS is for fetching packages; git, autoconf, automake and texinfo
# are for building from git.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      build-essential pkg-config ca-certificates \
      git autoconf automake texinfo \
      libgnutls28-dev libncurses-dev zlib1g-dev && \
    rm -rf /var/lib/apt/lists/*

# For master, the commit to build, so a new one isn't served from cache.
# Declared here so a new commit doesn't redo the packages above.
ARG EMACS_COMMIT

# From GitHub's mirror, as Savannah is often slow: master, or a release's
# emacs-X.Y tag.
RUN if [ "$EMACS" = master ]; then ref=master; else ref="emacs-$EMACS"; fi && \
    git clone --depth 1 --branch "$ref" \
      https://github.com/emacs-mirror/emacs.git /tmp/emacs && \
    cd /tmp/emacs && \
    ./autogen.sh && \
    ./configure --prefix=/opt/emacs \
                --without-x --without-native-compilation \
                --without-sound --without-dbus --without-selinux && \
    make -j"$(nproc)" && \
    make install

FROM ubuntu:26.04 AS test

# python3 runs melpazoid's checks, see tools/melpazoid.py.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      curl git ca-certificates unzip python3 \
      libgnutls30t64 libncurses6 zlib1g && \
    rm -rf /var/lib/apt/lists/*

COPY --from=build /opt/emacs /opt/emacs
ENV PATH="/opt/emacs/bin:/root/.local/bin:$PATH"

RUN curl -fsSL https://raw.githubusercontent.com/emacs-eask/cli/master/webinstall/install.sh | sh

# The .NET SDK, which both servers' integration tests need.  Ubuntu 26.04
# packages only SDK 10, and csharp-ls 0.29.0+ needs SDK 11.
FROM test AS dotnet

RUN apt-get update && \
    apt-get install -y --no-install-recommends libicu78 && \
    rm -rf /var/lib/apt/lists/*

ENV DOTNET_ROOT=/opt/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1
ENV PATH="$DOTNET_ROOT:/root/.dotnet/tools:$PATH"

RUN curl -fsSL --retry 5 https://dot.net/v1/dotnet-install.sh | \
      bash -s -- --channel 11.0 --install-dir "$DOTNET_ROOT"

# Restore the fixture once, so a test run needs no network.
COPY test/fixtures /tmp/fixtures
RUN dotnet restore /tmp/fixtures/hello/Hello.sln && rm -rf /tmp/fixtures

# For test/eglot-csharp-csharp-ls-integration-tests.el: a pinned csharp-ls.
# Bump CSHARP_LS on purpose, not by accident.
FROM dotnet AS csharp-ls

ARG CSHARP_LS=0.30.0
RUN dotnet tool install --global csharp-ls --version "$CSHARP_LS"

# For test/eglot-csharp-roslyn-integration-tests.el: Microsoft's Roslyn
# language server.  Only prerelease builds are published.
FROM dotnet AS roslyn

ARG ROSLYN_LS=5.12.0-1.26426.8
RUN dotnet tool install --global roslyn-language-server --version "$ROSLYN_LS"
