# PLAN: Azure Functions for FOCUS Cost Correction

Companion to the design document. This plan covers how to build the functions, in what order, and how each piece is verified. It does not restate the design rules; see the design document for correction logic, checkpoint fields, and lifecycle policy.

## 1. Goals

- Replace the hand-run notebooks with event-driven Azure Functions.
- Produce corrected FOCUS output in the `raw` container, idempotent per subscription and billing month.
- Reconcile before any swap. A failed reconciliation leaves the previous good output untouched.
- Match the notebook output row for row before the notebooks are retired.

## 2. Non-goals

- Changing correction rules. Rules live in versioned blob files and are carried over as-is.
- Management group exports. Ruled out: they don't support FOCUS or CSP subscriptions.
- Building the downstream Parquet conversion. It already exists; this plan only adds the completion marker it subscribes to.

## 3. Stack

| Item | Decision |
|---|---|
| Runtime | Azure Functions, isolated worker model (in-process support ended November 10, 2026) |
| Language | Python or C#, whichever the team already uses. Pick one and keep it for all functions. |
| Hosting | Dedicated plan with Always On enabled |
| Orchestration | Durable Functions |
| Event delivery | Event Grid subscriptions filtered by path and suffix |
| Storage | Azure Blob Storage, hierarchical namespace enabled (to be verified in the portal) |
| Telemetry | Application Insights |
| Tests | Unit tests for rules, integration tests against Azurite, and a parity run against the notebook output |

## 4. Function inventory

| # | Function | Type | Trigger | Responsibility |
|---|---|---|---|---|
| F1 | `on_manifest` | Event Grid trigger | Manifest blob written (filtered) | Validate event, read checkpoint, start or mark pending orchestration. Stays thin. |
| F2 | `reservation_log_upsert` | Event Grid or queue trigger, started by F1 | Manifest for one subscription | Upsert that subscription's rows into the month's reservation log, using ETag-conditional writes with retry. |
| F3 | `correction_orchestrator` | Durable orchestrator | Started by F1 with deterministic ID (subscription + billing month) | Coordinates setup, barrier, fan-out, final swap, and continue-as-new. |
| F4 | `setup_activity` | Durable activity | Called by F3 | Validate rules, resolve price sheet, check barrier, build reservation lookup, record input versions. |
| F5 | `process_partition_activity` | Durable activity | Fan-out from F3, one per partition | Stream a partition, apply correction rules, write temp output, return summary. |
| F6 | `finalize_activity` | Durable activity | Called by F3 after fan-out | Reconcile totals, swap temp to raw, write completion marker, or block and alert. |
| F7 | `price_sheet_download` | HTTP or queue trigger | Called by F4 when the sheet is missing | Idempotent pull of the retail price sheet for a billing month. |
| F8 | `alert_sender` | Internal helper | Called by any function on a failure or event | Writes a structured Application Insights custom event. Alert rules live in Azure. |

Notes:
- F2 runs before F3 for the same subscription. F3 waits on F2's completion record through the barrier, not through a direct call.
- F1 never does heavy work. Its only jobs are validation, checkpoint reads, and starting or flagging an instance.

## 5. Shared modules

Build these first. Both the functions and the notebook parity run import them.

- `rules/` — loads and validates rule files. Pure functions. No I/O inside the rule logic itself.
- `correction/` — applies the 13.5% rule to pay-as-you-go rows, and the reservation rebuild. Input: a row and the lookup. Output: corrected row.
- `lookup/` — reservation lookup with the lookback walk and the 60-month cap.
- `checkpoint/` — read, conditional write by ETag, and pending-run handling.
- `storage/` — blob helpers: streaming reads, temp writes, atomic move, marker write.
- `telemetry/` — structured event names and fields.

Event names to define once, used everywhere: `run_succeeded`, `run_failed`, `validation_failed`, `reconciliation_mismatch`, `barrier_timeout`, `price_sheet_missing`, `price_sheet_fallback`, `lookback_cap_exceeded`, `override_applied`, `dead_letter_received`.

## 6. Build order

Each phase ends with a verification gate. Do not start the next phase until the gate passes.

### Phase 0: Environment and contracts
- Create the function app on the dedicated plan. Enable Always On.
- Create containers: `stage`, `temp`, `raw`, and the reference and rule containers.
- Verify hierarchical namespace is on. Open item 1 in the design.
- Define JSON schemas for: rule files, checkpoint record, expected-subscription list, completion marker, and reservation log rows.
- Gate: schemas reviewed and committed. Storage account configuration recorded.

### Phase 1: Shared correction logic
- Implement `rules/`, `correction/`, and `lookup/` as pure functions.
- Port existing notebook logic and rule files without changing behavior.
- Unit tests cover each rule, each edge case (spot, other pricing categories), the lookback walk, and the cap.
- Gate: all unit tests pass. Rules validation rejects bad inputs: a discount rate outside 0 to 1, conflicting match conditions, missing required fields.

### Phase 2: Checkpoint and storage
- Implement `checkpoint/` with ETag-conditional writes and the pending-run logic.
- Implement `storage/` helpers for streaming, temp write, atomic move, and marker write.
- Tests against Azurite: concurrent conditional writes lose cleanly and retry; a pending run is never dropped; temp writes never appear in `raw`.
- Gate: race tests pass repeatedly (run at least 50 iterations, since the singleton race is timing-dependent).

### Phase 3: Reservation log (F2)
- Upsert by subscription plus transaction ID.
- Conditional write on ETag, retry on conflict.
- Tests: rerun replaces that subscription's rows and does not duplicate them; two subscriptions writing concurrently both survive.
- Gate: a month's log built from two subscriptions matches the notebook's reservation lookup for that month.

### Phase 4: Partition processing (F5)
- Stream a partition, apply correction, write temp output with a deterministic name, return a summary.
- Tests: output for a sample partition matches the notebook output row for row. A retried activity overwrites its own temp file and produces identical output.
- Gate: parity on at least one full real partition.

### Phase 5: Setup and barrier (F4)
- Validate rules, resolve the price sheet, check the barrier, build the lookup, record versions.
- Price sheet: if missing, call F7 and wait with a timeout. If that fails, fall back to the most recent sheet and mark provisional.
- Barrier: wait on a durable timer; alert after about one day.
- Gate: tests cover the missing-sheet path, the fallback path, and barrier timeout.

### Phase 6: Orchestrator and final swap (F3, F6)
- Orchestrator: setup, fan-out with concurrency cap, finalize, pending-run check, continue-as-new.
- Finalize: reconcile totals, one-operation move from `temp` to `raw` (hierarchical namespace), completion marker, checkpoint update. On mismatch, block and alert.
- Override path: field on the checkpoint tied to run ID, clears after use, emits an event.
- Gate: end-to-end test on a synthetic month with two subscriptions. Mismatch test confirms the previous output in `raw` is untouched.

### Phase 7: Triggers (F1, F7, F8)
- Event Grid subscription on the manifest path, with dead-letter configured.
- Thin trigger: validate, check instance status, start or record pending.
- F7 price sheet download, idempotent with a status marker.
- Gate: duplicate events produce one run. A newer manifest during a run is recorded as pending and processed afterward.

### Phase 8: Lifecycle, alerting, and observability
- Deploy the lifecycle policy from the design, with real container names.
- Create Application Insights alert rules on the event names from section 5.
- Gate: a deliberately failed test run fires the high-priority alert. A deliberately dead-lettered event fires the dead-letter alert.

### Phase 9: Parity and cutover
- Run the functions and the notebooks side by side on one full billing month.
- Diff corrected output row for row.
- Keep the notebooks available but stop scheduling them once parity holds for two consecutive months.
- Gate: zero unexplained differences. Any difference is explained and either fixed or accepted in writing.

## 7. Configuration

Settings to set and record in the repo:

- `host.json`: `maxConcurrentActivityFunctions` lowered from the dedicated-plan default. Start at 4, tune against memory on a real partition.
- Durable: explicit task hub name per environment.
- App settings: container names, rule file paths, price sheet path pattern, lookback cap (60), barrier timeout (about 24 hours), price sheet wait limit, Application Insights connection.
- No secrets in code. Use managed identity for storage access.

## 8. Testing strategy

| Level | What | Tool |
|---|---|---|
| Unit | Rules, correction logic, lookup walk, validation | pytest or xUnit |
| Integration | Blob reads and writes, conditional writes, checkpoint races | Azurite |
| Orchestration | Fan-out, continue-as-new, pending runs, override | Durable test harness |
| Parity | Function output vs notebook output | Diff script on one real month |
| Failure | Reconciliation mismatch, missing price sheet, dead-letter, barrier timeout | Injected faults in test environment |

Keep one fixture month of synthetic data small enough to run in CI. Keep one real month for parity, stored outside source control.

## 9. Deployment

- Infrastructure as code for the function app, storage, Event Grid subscriptions, and alert rules.
- Deploy to a non-production environment first. Run the synthetic month end to end.
- Promote to production only after parity is confirmed on a real month.
- Rollback: disable the Event Grid subscription. Notebooks remain available until cutover is complete.

## 10. Risks

| Risk | Mitigation |
|---|---|
| Singleton race loses a pending run | Conditional ETag write on pending record; race test in Phase 2 |
| Event Grid duplicates | Idempotent instance ID; checkpoint comparison of run IDs |
| Memory pressure on ~1 GB partitions | Streaming; concurrency cap; measure on a real partition in Phase 4 |
| Reservation lookup misses past months | Lookback walk with 60-month cap and alert |
| Price sheet late on first days | Durable wait, fallback, provisional flag, reprocess next day |
| Silent wrong numbers | Reconciliation blocks the swap; parity gate before cutover |
| Lifecycle deletes something needed | Delete scoped to `temp/` only; stage only tiers, never deletes |

## 11. Open items to resolve before Phase 0 exits

1. Confirm hierarchical namespace in the portal.
2. Confirm whether the existing Parquet conversion fires per file or on a month-level trigger. If per file, the completion marker from Phase 6 is required.
3. Confirm how the lifecycle delete rule handles empty directories under `temp/`.
4. Replace placeholder container names in the lifecycle policy and app settings.
5. Choose the language (Python or C#).

## 12. Definition of done

- All functions deployed to production and triggered by real manifests.
- Two consecutive months match notebook output with zero unexplained differences.
- Alert rules verified by deliberate failure.
- Notebooks retired from the schedule.
- This plan and the design document updated to reflect what was actually built.
