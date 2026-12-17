# Engine alignment on 27219645

## Architectural decisions

The local Windows solo simulator must reproduce independent observations, including order at restored decision points. See [the roadmap](PARITY_PLAN.md) for the coverage gates.

| Gate | Choice and driver | Cost and failure | Rejected alternatives |
|---|---|---|---|
| Domain | Own history at contact and ordering at the tick driver for repeatability | Explicit lifetime transfer, reject ambiguous continuation | Owner heuristics, parallel engines |
| Data | Local immutable captures and separately versioned diagnostics preserve evidence | Missing fields limit verification | Editing fixtures, replicated storage |
| Workflow | Sequential phases per match preserve ordering | Parallelism across matches only | Implicit iteration order, event bus |
| Integration | Extend opt-in traces for first differences | Bound memory and report drops | Totals, universal telemetry |
| Modules | Enforce leaf imports to reduce cycles | Extra typed inputs, fail on back edges | Cosmetic moves, services |
| Release | Separate mechanical replay hashes and behavior gates | Longer checks, isolate regressions | Win checks, maintaining obsolete paths |
| Reliability | Reproduce seeds and forks to detect contamination | Repeat cost, reject disagreement | Single run, distributed orchestration |
| Operations | Existing offline runner under same user for evidence | Stop on unresolved command | Blind retry, shared listener pool |
| Risk | Unknowns stay open for independent validation | Incomplete coverage limits claims | Self-replay proof, exhaustive state exploration |

Hosting, compliance, safety, security, identity, clients, deployment, commercial and cost gates unchanged. No new external access.

## Code decisions before implementation

| Gate | Choice and driver | Quick and elaborate alternatives rejected |
|---|---|---|
| Fit | Extend existing Zig modules for compatible callers | Patch fixtures, rewrite |
| Responsibilities | Leaf queries consume data to reduce coupling | World access, service interfaces |
| Interfaces | Explicit slices and values for bounded queries | Globals, generic providers |
| Types | Integer lifetimes and f32 for exact comparison | Model names, numeric emulators |
| State | Match-local order and hit history for forks | Slot guesses, global registry |
| Abstraction | Share actual rules at one call boundary | Copies, behavior framework |
| Errors | Fail on invalid windows and report overflow | Silent clipping, error service |
| Resources | Fixed diagnostic budget for hot loops | Unbounded arrays, custom pool |
| Concurrency | One writer per simulation for reproducibility | Unordered tasks, actor system |
| Dependencies | Zig and PowerShell already present | Manual audit, external parser dependency |
| Performance | Measure matched workflows for useful throughput | Speculation, synthetic scaling alone |
| Configuration | Explicit trace window for reproducibility | Hardcoding, global configuration |
| Compatibility | Native behavior decides internal sequencing | Preserve known errors, dual runtimes |
| Tests | Compare recorded observations and fork continuations | Totals, exhaustive fixtures |
| Observability | Trace target decisions to explain first differences | Position only, continuous logging |
| Readability | Organize by ownership and cite method RVAs | Flat tree, generated wrappers |
| Enforcement | Run import and strict gates to detect regressions | Manual review only, new CI service |

Security unchanged. No additional gates.
