# dayu-fins

Independent local JSON CLI, protocol version 1. Python 3.12 / macOS arm64; no LLM calls. Light includes local HTML/Docling JSON reading and SEC downloads; Full adds PDF conversion. It is separate from Lynx.app and Lynx.dmg.

```sh
bash scripts/build-dayu-fins.sh --tier light
bash scripts/build-dayu-fins.sh --tier full
export DAYU_FINS_DIST="$PWD/.build/dayu-fins-dist"
LYNX_DAYU_INTEGRATION=1 PYTHONPATH=dayu-fins/src python3.12 -B -m pytest dayu-fins/tests -q
LYNX_DAYU_INTEGRATION=1 bash scripts/test.sh
```

Builds download only the locked standalone runtime, hash-locked wheels and SHA-256 verified upstream dayu wheel. Reuse `--cache-dir`, `--dayu-wheel`, and pip's wheel cache. Neither build installs into the user's Python. Packages land under `.build/dayu-fins-dist`; `--output-dir` selects another local build output. Stable archive metadata uses epoch 0; identical signing toolchain and inputs are required for byte-identical binaries. Requirements `.in` files record direct versions; `.lock` files include every transitive dependency and accepted hashes for macOS arm64 Python 3.12.

Both integration commands require the same explicit `DAYU_FINS_DIST` (set it to your `--output-dir` when overridden). They consume the wrapper source version, with no fallback to earlier local builds. Python requires both archives, checksum sidecars, extracted smoke packages, verified upstream provenance and current adapter source; missing or stale inputs fail. Ordinary source-only pytest runs skip the explicitly marked package integration. Swift's real-package test also requires the isolated PDF model fixture at `.build/dayu-fins-models/current`; it copies that fixture rather than downloading models again.

All CLI commands return one JSON envelope (`ok`, `protocolVersion`, `command`, `data`; failures also have `error`). Commands: `status`, `models status/download/verify`, `download`, `process`, `tools list/call`, `template`. `tools list` supplies the nine read tools and their exact arguments. Errors use exit codes 2 (arguments), 10 (workspace), 20 (Full required), 21 (SEC contact required), 22 (models missing), 30 (tool), 40 (network/all downloads failed), 1 (internal).

SEC contact resolution: explicit `--sec-user-agent-file`, `SEC_USER_AGENT_FILE`, `SEC_USER_AGENT` (external CLI compatibility), then managed `plugins/dayu-filings/sec-user-agent`. Store the file with mode 0600. No plaintext command-line option exists. Neither status nor logs expose its content. The Swift host owns contact saving, installation, enablement and skill synchronization.

Downloads use incremental semantics: `--overwrite` still replaces fetched target documents but never authorizes whole-company or whole-form pruning. Other periods, forms, materials and their indices remain intact; no matching documents means no automatic processing. Missing/filtered placeholders do not count as usable success when all real attempts fail. Each local read-tool invocation gives Edgar a disposable cache before its first import, restores the inherited cache setting afterward, and removes only that temporary directory; it never maintains the caller's HOME or shared Edgar cache.

`--models-dir` / `DAYU_MODELS_DIR` identifies the concrete artifact directory, not its parent. With the managed `plugins/dayu-filings/current/python/bin/python3` layout, paths resolve relative to the host data root. Model download only writes an empty staging directory and never commits `current`. Full model installation costs approximately 0.5–1 GB of additional download and disk; assess available space before running it. Verification must be a **new CLI process** after download or before reuse:

```sh
<full-package>/bin/dayu-fins models download --stage-dir <models-root>/.staging-ID
<full-package>/bin/dayu-fins models verify --models-dir <models-root>/.staging-ID
```

Verification and PDF parsing clear inherited HF/Docling cache variables before importing model libraries, force offline model loading, use disposable caches and preserve a read-only artifacts directory. Missing/incompatible models return 22. Only the host installer pairs runtime and model commits. This CLI never installs or switches itself, touches skills, or deletes a financial workspace. Local read tools do not construct DefaultFinsRuntime or recover batches. Default workspace creation is lazy on write commands.

Release workflow is independent and uses `--latest=false`; do not release from this implementation task. Before an actual release, run the package smoke plus separate Full model download/verify and review this package's third-party notices. Models remain external assets with their own upstream licenses.

Build tooling requires Python 3.12 (`DAYU_FINS_BUILD_PYTHON` selects its executable). The sole version source is `dayu_fins.__version__`; pyproject derives package metadata from it. `bash scripts/build-dayu-fins.sh --print-version --tag dayu-fins-v<version>` validates a release tag before any build/download.
