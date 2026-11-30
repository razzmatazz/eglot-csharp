# Plans

Design plans for eglot-csharp. This index is where each plan's status is
tracked; update it whenever a plan is added or its state changes.

Status: 📝 proposed · 🚧 in progress · ✅ done · ❌ dropped

| Status | Plan | Notes |
|:---:|---|---|
| ✅ | [csharp-ls-integration-test.md](csharp-ls-integration-test.md) | Guards the handler and advice changes in the next two; found the advice is still needed. |
| ✅ | [inert-on-load.md](inert-on-load.md) | Supersedes the `.cshtml` opt-out and its autoload from cshtml-razor-support. Manual `emacs -Q` checks not yet done. |
| 📝 | [simplify-eglot-csharp.md](simplify-eglot-csharp.md) | After inert-on-load; touches the same code. |
| ✅ | [cshtml-razor-support.md](cshtml-razor-support.md) | Shared-connection adoption and cross-file navigation not yet manually verified. |
| ✅ | [transitive-metadata-navigation.md](transitive-metadata-navigation.md) | |
| ✅ | [multiple-servers.md](multiple-servers.md) | Adds Roslyn LSP as an option alongside csharp-ls. Step 4 (`MetadataAsSource` adoption, source-generated URIs) not done. |
