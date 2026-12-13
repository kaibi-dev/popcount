# Contributing to Popcount

Use Python 3.11 or newer and Zig 0.17.1. Run `python check.py` at the repository root. This builds the shared library, checks Zig formatting, runs native and Python tests, and replays both scenarios under both patches. No game, network or second checkout is needed.

If a change affects speed, include `python -m popcount bench --layout examples/terrace.json --compare` results with CPU and compiler version. Keep setup cost separate from warm batch timing. For behavior changes, include the smallest synthetic layout, rules and action sequence that expose the difference. Please keep personal traces, game files, third-party assets and compiled libraries out of commits.

## Architecture decisions

The users are local experimenters who need fast repeatable searches and an independent way to diagnose disagreements. [DESIGN.md](DESIGN.md) describes the algorithms.

| Area | Decision and driver | Cost and failure behavior | Alternatives considered |
| --- | --- | --- | --- |
| Domain and boundaries | Python owns scenario loading and the reference. Zig owns the hot loops. Optional MCP inspection lives separately so contributors can work offline. | Two implementations need parity tests. A mismatch fails verification. | A Python-only loop misses the speed target. A separate simulation service adds process overhead. |
| Data and APIs | Version the JSON trace and native ABI independently. Use hashes to identify the loaded scenario. | Bump the ABI on incompatible layout changes. Reject incompatible binaries and mismatched traces. | A version label misses file edits. A schema registry adds a network dependency. |
| Integration and trust | Inspect optional MCP source as syntax. Only explicit live captures load a trusted checkout's Python bridge. | The parser depends on declaration shape. A missing or ambiguous checkout must be resolved with `--tool`. | Importing the MCP server would execute code. Bundling another copy would create two owners. |
| Release and reliability | Build locally and compare both engines before merging. Keep one command usable in a clean checkout. | Contributors need Zig for the full check. A missing compiler or failing test stops verification. | Manual spot checks miss drift. Shipping prebuilt libraries requires a signing and distribution process. |

This change leaves hosting, tenancy, accounts, regulated data, physical safety, distributed storage, cloud deployment, service operations, billing and commercial planning outside scope. There is no hosted runtime. No additional architecture gates apply.

## Code decisions

| Area | Choice and reason | Simpler and more elaborate alternatives |
| --- | --- | --- |
| Fit and responsibilities | Keep the existing Python package and isolate optional checkout discovery so core rules can be imported alone. | Hardcoded sibling paths break normal clones. A plug-in registry exceeds two integrations. |
| Interfaces and configuration | Accept an explicit path or a unique known sibling. Discovery occurs only on use. | A working-directory guess is unstable. Persistent machine configuration is unnecessary. |
| State, resources and performance | Keep immutable scenario data across calls and give each call its own scratch space for deterministic batches. | Recompiling per episode wastes time. A global buffer pool adds synchronization. |
| Errors and security | Fail on ambiguous sources and keep audit free of imports from other checkouts. | Choosing the first folder risks running unintended code. A separate sandbox is unnecessary for static parsing. |
| Compatibility and dependencies | Support both checkout names with standard-library path handling. | Renaming existing checkouts breaks local workflows. A package dependency couples releases. |
| Tests and enforcement | Use a temporary synthetic interface in unit tests. Check real siblings explicitly with `python -m popcount audit`. | Skipped tests hide regressions. Cloning another repository during tests breaks offline use. |
| Readability and diagnostics | Print the failed check and return a nonzero exit code for scripts. | A single success flag hides failures. A logging framework adds no value here. |

The setup leaves numeric representations, policy abstractions, concurrency, cancellation and runtime telemetry unchanged. No additional code gates apply.
