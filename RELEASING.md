# Releasing eglot-csharp

The steps below use 0.3.0 as the new version and 0.2.1 as the previous one.

1. Check that `make ci`, `make roslyn-image integration` and
   `make melpazoid` pass, and that CI is green on `main`.

2. Make one commit, "Release 0.3.0", that:
   - sets `;; Version: 0.3.0` in `eglot-csharp.el`
   - sets the version in `Eask` to `"0.3.0"`
   - adds `## [0.3.0] - YYYY-MM-DD` under `## [Unreleased]` in
     `CHANGELOG.md`, so the Unreleased entries move into it

3. Tag it with a plain tag, no `v` prefix, and push:

   ```sh
   git tag 0.3.0
   git push origin main 0.3.0
   ```

4. Create the GitHub release, titled like the changelog heading. Its notes
   are that changelog section followed by a compare link:

   ```sh
   gh release create 0.3.0 --title "[0.3.0] - YYYY-MM-DD" --notes-file notes.md
   ```

   ```
   **Full Changelog**: https://github.com/razzmatazz/eglot-csharp/compare/0.2.1...0.3.0
   ```

MELPA builds from `main` and MELPA Stable from tags, so nothing needs to be
submitted.
