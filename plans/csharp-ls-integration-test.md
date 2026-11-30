# Plan: Integration Test Against a Real csharp-ls

## Goal

Catch in CI what the ERT suite can't: that csharp-ls starts, loads a
solution, receives our settings, and that navigation into decompiled
sources works.

Do this before [inert-on-load.md](inert-on-load.md) and
[simplify-eglot-csharp.md](simplify-eglot-csharp.md): both change how the
`csharp:/` handler and `eglot-path-to-uri` advice are installed, and only a
real server returns `csharp:/` URIs.

## Background

CI (`.github/workflows/test.yml`, `make ci`) runs compile, lint and ERT
tests on Emacs 30.2 and 31.1 in Docker. The ERT tests cover in-process
logic only; anything needing a server uses a throwaway pipe process. The
image has no .NET SDK and no csharp-ls.

Gaps:

- csharp-ls 0.29.0 needs the .NET 11 SDK; nothing checks that the
  documented setup works.
- We test what we send in `initializationOptions`, not that csharp-ls
  accepts it. A key-name mismatch, like the 0.1.x bug, would pass CI.
- Solution loading and `csharp:/` navigation, including decompiled
  sources, are never exercised.

csharp-ls 0.29.0's `$/csharp/debugInfo` reports the effective
configuration, which lets a test check our settings arrived.

## Design

### Image

Add an `integration` stage to the `Dockerfile`, built on the existing
image:

- .NET 11 SDK via `dotnet-install.sh --channel 11.0` (check first whether
  Ubuntu 26.04 packages it).
- `dotnet tool install --global csharp-ls --version 0.29.0`, pinned so a
  new release can't break CI unannounced; bump it on purpose.

The plain ERT jobs keep using the smaller image.

### Fixture

`test/fixtures/hello/`: one `.sln`, one ASP.NET Core (`Sdk.Web`) Razor
Pages `.csproj` targeting `net10.0` (also proves older targets load under
SDK 11), a `Program.cs` using `Console.WriteLine`, and `Pages/Index.cshtml`
whose `@Model.Greeting` points into `Pages/Index.cshtml.cs`. Restore it in the image build, or rely on csharp-ls's
new automatic restore and allow for the time it takes.

### Test

`test/eglot-csharp-integration-tests.el`, separate from the unit suite:

1. Open `Program.cs` in `csharp-mode` (built into Emacs 30+, needs no
   grammar), enable `eglot-csharp-mode` with non-default settings, e.g.
   `eglot-csharp-log-level` "debug".
2. Wait, with a timeout, until the connection is up and the solution has
   loaded. Find out what signals "loaded": `$/progress` end, or polling
   `$/csharp/debugInfo`.
3. Call `$/csharp/debugInfo`; check the effective configuration matches
   what we set. Look at the response shape first.
4. `textDocument/definition` on `Console`: expect a `csharp:/` URI, and
   that `find-file` on it gives a read-only buffer with decompiled
   source.
5. From the decompiled buffer, `textDocument/definition` on a type in a
   signature (e.g. `TextWriter`) lands in another decompiled buffer. This
   exercises the `eglot-path-to-uri` advice.
6. Open `Pages/Index.cshtml` in `eglot-csharp-cshtml-mode`: it joins the
   `.cs` buffers' server rather than starting a second one, and
   `textDocument/definition` on `Greeting` lands in `Index.cshtml.cs`.
7. Shut the server down in an `unwind-protect`.

Navigation (4–6) is part of the first version, not a later addition: it is
what guards the handler and advice changes in inert-on-load.

Write the setup (open fixture, wait for load, tear down) as reusable
helpers, so later plans can add cases. inert-on-load adds one: two buffers
on one server, disabling the mode in one leaves the other working. It
can't go in now, since today disabling the mode shuts the server down.

### Make and CI

- `make integration-image` builds the `integration` image; `make
  integration` runs the new test file in it.
- CI steps on both Emacs versions, after the unit tests. Cache the image
  layers; the fixture is restored in the image, so NuGet needs no cache.
- Not part of `make ci`, which stays fast.

## Open questions

- Does csharp-ls read `solutionPathOverride` and `analyzersEnabled` only
  at `initialize`? Testing both delivery paths here would settle whether
  `eglot-workspace-configuration` could replace those options (see
  [simplify-eglot-csharp.md](simplify-eglot-csharp.md)).
  **Answered: no.** Sent only through `eglot-workspace-configuration`,
  0.29.0 loads the overriding solution and reports both settings
  (`eglot-csharp-itest-workspace-configuration-settings`).
- Is the `eglot-path-to-uri` advice still needed? **Answered: yes.**
  Without it, csharp-ls 0.29.0 adds the cached decompiled file, which sits
  under the project root, to the project: `Console` in `Program.cs` then
  resolves to the cached copy. Navigation from that buffer only seems to
  work because of this. With the advice, definition and hover work from
  decompiled buffers, but find references and implementation return
  nothing, a csharp-ls limitation. Source-generated files were
  inconclusive: implementation on a `[GeneratedRegex]` method returned no
  generated file either way. A cache outside the project root would stop
  a leaked `file://` URI from pulling the file into the project.
- Image size and job time with the SDK; consider running the job only on
  `main` and on a schedule if it's slow. **Answered: not needed.** The
  integration image is 1.33 GB against 442 MB, but a whole CI job takes
  under 3 minutes on a cold cache and about 1.5 with cached layers; the
  integration tests themselves take about 20 s.

## Steps

1. Dockerfile stage and `make integration`.
2. Fixture solution.
3. Test file with all of the test steps above, navigation included.
4. CI job.
5. README "Testing" section: what the integration test covers and how to
   run it.
