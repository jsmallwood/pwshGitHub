# FUNCTIONS: Detailed Plan per Function

Companion to PLAN.md (build order, risks, testing) and the design document (correction rules, checkpoint fields, lifecycle policy). This file specifies each function: trigger, inputs, outputs, steps, idempotency, failure handling, telemetry, configuration, and tests.

Conventions used throughout:
- **Billing month key**: `YYYY-MM`, taken from the manifest's export period.
- **Instance ID**: `{subscriptionId}:{billingMonth}`. Used as the Durable orchestration instance ID, which acts as the lock.
- **Checkpoint**: one record per subscription and billing month (fields in the design document). Read and written with ETag-conditional writes.
- **Paths**: `stage/`, `temp/`, `raw/`, `reference/rules/`, `reference/prices/`, `reference/reservations/`, `reference/subscriptions/`, `markers/`.
- **Event names**: as defined in PLAN.md section 5. Every event carries `subscriptionId`, `billingMonth`, `runId` where applicable.

---

## F1: `on_manifest` (Event Grid trigger)

**Purpose.** Entry point for every FOCUS manifest. Decides whether to start a run, record a pending run, or ignore the event. Does no heavy work.

**Trigger.** Event Grid subscription on `stage/` with suffix filter for the manifest file name. Dead-letter container configured on the subscription.

**Inputs.** Event Grid event: blob URL, event time, event ID. The manifest blob itself (read only for its run ID and export period).

**Outputs.**
- A started orchestration (F3), or
- A pending run ID written to the checkpoint, or
- A logged no-op (duplicate delivery).

**Steps.**
1. Parse the event. Reject anything that doesn't match the expected path shape. Log `validation_failed` and return.
2. Read the manifest blob. Extract `subscriptionId`, `billingMonth`, `runId`. Reject if any is missing or malformed.
3. Check the expected-subscription list version is readable. If not, log and fail (F3 would fail anyway).
4. Read the checkpoint for `{subscriptionId, billingMonth}`.
   - If `checkpoint.latestRunId == runId` and status is `completed`: duplicate delivery. Log and return.
5. Check orchestration status for instance ID `{subscriptionId}:{billingMonth}`.
   - **Running**: write `pendingRunId = runId` to the checkpoint using a conditional write on ETag. Retry on conflict (re-read, re-check that `runId` is newer than current pending, write again). Return. The running orchestrator picks it up before it finishes (F3 step 10).
   - **Completed, failed, terminated, or not found**: start a new orchestration with the instance ID and input `{subscriptionId, billingMonth, runId, manifestPath}`.
6. Log `run_started` or `run_queued_pending`.

**Idempotency.** Safe under Event Grid's at-least-once delivery. Duplicate events hit the duplicate check in step 4 or the running check in step 5. Starting a second instance with the same ID while one is running is refused by Durable, which F1 handles as the pending path.

**Failure handling.**
- Transient storage errors: Event Grid retries, and the function itself retries reads with backoff.
- Persistent failures: after retries are exhausted, the event lands in the dead-letter container. The dead-letter alert fires.
- Conditional-write conflicts on pending: re-read and retry up to a small bound (for example 5), then fail the event so it dead-letters rather than dropping the pending run.

**Telemetry.** `run_started`, `run_queued_pending`, `duplicate_ignored`, `validation_failed`.

**Configuration.** Manifest path pattern; checkpoint container and path; orchestrator name; retry bound.

**Tests.**
- Duplicate event with same run ID: no new orchestration.
- Newer run ID while running: pending recorded, no second instance.
- Newer run ID while completed: new orchestration started.
- Pending write racing with orchestrator completion: pending run is not lost (covered by the race test in PLAN Phase 2, exercised here end to end).
- Malformed manifest: `validation_failed`, no orchestration started.

---

## F2: `reservation_log_upsert` (triggered for each subscription's manifest)

**Purpose.** Brings the consolidated monthly reservation transaction log up to date with one subscription's purchase rows. Runs before correction for that subscription.

**Trigger.** Started by F1 as a sub-step, or on its own queue message `{subscriptionId, billingMonth, runId, manifestPath}` enqueued by F1. Queue is preferred so a slow upsert doesn't block F1 and so retries are controlled.

**Inputs.**
- The subscription's reservation purchase rows for the billing month, read from the subscription's FOCUS export (reservation purchase lines only).
- The current monthly log: `reference/reservations/{billingMonth}.csv`.

**Outputs.**
- Updated monthly log.
- A completion record: `reference/subscriptions/{billingMonth}/{subscriptionId}.done` containing `runId`, row count, log version (ETag) after write.

**Steps.**
1. Extract reservation purchase rows from the subscription's export for the billing month. Normalize to the log schema.
2. Load the current log with its ETag. If it doesn't exist, start from an empty table with the header row.
3. Remove all existing rows where `subscriptionId == X`. Insert the new rows keyed by `(subscriptionId, transactionId)`. Rerun replaces, not duplicates.
4. Write the log with `If-Match: <ETag>`. On 412 (precondition failed), re-read, redo steps 3 and 4. Bound the retries (for example 10) with jittered backoff.
5. After a successful write, write the completion record with the new ETag and `runId`.
6. Log `reservation_log_updated`.

**Idempotency.** Keyed upsert by `(subscriptionId, transactionId)` plus removal of that subscription's prior rows makes reruns produce the same content. The completion record is overwritten with the latest `runId`.

**Concurrency.** Several subscriptions can write the same month's log close together. The ETag condition serializes them. No lease is used.

**Failure handling.**
- Exhausted ETag retries: fail the queue message so it retries later. Alert after N failures.
- Malformed purchase rows: reject the whole subscription's batch, do not write partial data, log `validation_failed` with the row number.
- Missing source file for a subscription with no reservations: write an empty-set completion record so the barrier still passes.

**Telemetry.** `reservation_log_updated` (row counts, ETag before and after), `reservation_log_conflict` (retry count), `validation_failed`.

**Configuration.** Log path pattern; retry bounds; reservation purchase line filter (based on the existing notebook rule).

**Tests.**
- Two subscriptions writing concurrently: both sets of rows present.
- Rerun for one subscription after a change: its old rows removed, new rows present, other subscriptions' rows unchanged.
- Empty subscription: completion record written, log unchanged.
- Conflict retry path: forced 412 on first attempt, succeeds on second.

---

## F3: `correction_orchestrator` (Durable orchestrator)

**Purpose.** Coordinates one subscription's correction for one billing month, from setup through the final swap, and handles pending runs before finishing.

**Trigger.** Started by F1. Instance ID `{subscriptionId}:{billingMonth}`.

**Input.** `{subscriptionId, billingMonth, runId, manifestPath}`.

**Outputs.** Checkpoint updated to `completed` or `failed`. Corrected output in `raw/`. Completion marker written by F6. Or a continue-as-new restart for a pending run.

**Steps.**
1. Write checkpoint `status = started`, `runId`, timestamp. Conditional write.
2. Wait for F2's completion record for this subscription and `runId`. Use an external event or a bounded poll with a durable timer. If F2 hasn't completed within its timeout, mark failed and alert.
3. Call F4 `setup_activity`. Output: resolved paths, input versions, lookup handle, provisional flag, expected-list version. If F4 returns a validation failure, mark checkpoint failed, alert, and stop. No fallback to old rules.
4. Barrier: call F4's barrier check, or run it here. If not all subscriptions on the expected list have completion records for the billing month, wait on a durable timer and recheck. After about one day, raise `barrier_timeout` and wait for an operator decision (keep waiting, or proceed with override). Only the current month's log is subject to the barrier.
5. Read the partition list from the manifest. Fan out F5 `process_partition_activity`, one per partition, with `maxConcurrentActivityFunctions` respected.
6. Collect partition summaries. If any partition fails after its retry policy, mark run failed, alert, and skip finalize.
7. Call F6 `finalize_activity` with the summaries and the temp paths.
8. If F6 returns `blocked` (reconciliation mismatch) and no override is present for this run ID, mark checkpoint failed with the reason, leave temp files, stop.
9. If F6 returns `swapped`, mark checkpoint `completed`, record input versions and provisional flag, clear the reprocess flag if set.
10. Pending check: re-read the checkpoint. If `pendingRunId` is set and newer than `runId`, clear pending, then `continue-as-new` with the pending run ID as input. Otherwise finish.

**Determinism rules.** Orchestrator code must not call the clock, random, or I/O directly. Use durable timers and activities only. Keep payloads small: pass blob paths, not data.

**Idempotency.** Deterministic instance ID. Re-execution after a crash replays from history. Activities F4, F5, F6 are written to be safe to re-run.

**Failure handling.**
- Activity failure after retries: mark checkpoint failed, alert with the activity name and run ID.
- Orchestrator crash: Durable replays on restart. No data loss because the checkpoint is written at each stage.
- Override: read from the checkpoint (set by an operator), valid only when its run ID equals the current `runId`. Consumed once, cleared after the swap, and logged as `override_applied`.

**Telemetry.** `run_started`, `setup_completed`, `barrier_waiting`, `barrier_timeout`, `fanout_completed`, `run_succeeded`, `run_failed` (with stage), `override_applied`.

**Configuration.** Barrier timeout (about 24 hours); F2 wait timeout; continue-as-new limit; `maxConcurrentActivityFunctions` (host.json).

**Tests.**
- Happy path with two subscriptions and three partitions each.
- F5 failure on one partition: run fails, no swap, checkpoint failed.
- Mismatch from F6: blocked, temp preserved, previous raw untouched.
- Override with matching run ID: swap proceeds, override consumed.
- Override with a stale run ID: ignored.
- Pending run during execution: continue-as-new with the pending ID.
- Orchestrator replay after a simulated crash mid-fan-out: no duplicate work visible in output.

---

## F4: `setup_activity`

**Purpose.** Everything the run needs before partition processing: validated rules, the price sheet for the billing month, the barrier result, and the reservation lookup.

**Trigger.** Called by F3.

**Inputs.** `{subscriptionId, billingMonth, runId}`.

**Outputs.**
```
{
  rulesPath, rulesVersion,
  priceSheetPath, priceSheetVersion, provisional: bool, provisionalReason,
  reservationLogs: [{month, path, version}],   // every monthly log the lookup may touch
  expectedListVersion,
  barrierSatisfied: bool,
  lookupHandle
}
```

**Steps.**
1. **Rules.** Load all rule files from `reference/rules/`. Validate each: parses, required fields present, discount rate in [0, 1], no conflicting match conditions. Any failure returns `validationFailed` with file name and reason. Record each file's version (blob version ID or ETag).
2. **Price sheet.**
   - Look for `reference/prices/{billingMonth}.csv`.
   - If present: use it, record version.
   - If missing: call F7 `price_sheet_download` and wait with a timeout (for example 30 minutes). If it succeeds, use the new sheet.
   - If F7 fails or times out: find the most recent prior sheet, set `provisional = true`, `provisionalReason = "price_sheet_missing"`, and set `reprocessNextDay = true` on the checkpoint. Emit `price_sheet_fallback`.
   - If no prior sheet exists at all: fail validation.
3. **Expected list.** Read `reference/subscriptions/expected.json` and record its version. Confirm `subscriptionId` is on the list. If not, fail with a clear message (a new subscription needs the list updated first).
4. **Barrier.** For every subscription on the list, check for `reference/subscriptions/{billingMonth}/{sub}.done`. Return `barrierSatisfied` and the list of missing subscriptions. F3 owns the waiting loop; this function only reports state.
5. **Lookup.** Build the lookup handle. Reservation lookups for a transaction ID check the current month's log first, then walk back month by month up to the 60-month cap. Record the ETag of every log read. If the cap is exceeded during a run, the lookup returns a miss and the caller raises `lookback_cap_exceeded`.
6. Return the output object. Do not return data; return paths and versions only.

**Idempotency.** Read-only except for the price sheet download trigger, which is delegated to F7 and is itself idempotent. Safe to re-run.

**Failure handling.**
- Rule validation failure: return `validationFailed`. F3 stops the run. No fallback to older rules.
- Price sheet: fallback path above. The fallback is always recorded.
- Storage read errors: retried by the activity framework, then fail.

**Telemetry.** `validation_failed` (file, reason), `price_sheet_fallback`, `price_sheet_missing`, `barrier_status` (missing count), `lookup_initialized`.

**Configuration.** Paths; price sheet wait timeout; lookback cap (60 months); expected list path.

**Tests.**
- Valid rules, present price sheet: output complete, provisional false.
- Malformed rule file: validation fails with file name.
- Discount rate of 1.2: validation fails.
- Missing price sheet, download succeeds: uses new sheet.
- Missing price sheet, download fails: fallback, provisional true, reprocess flag set.
- No prior sheet at all: fails.
- Subscription not on expected list: fails with clear reason.
- Barrier with two of three subscriptions complete: `barrierSatisfied = false`, missing list correct.

---

## F5: `process_partition_activity`

**Purpose.** Applies correction to one partition of the FOCUS export and writes the corrected rows to a temp file. Returns only a summary.

**Trigger.** Fan-out from F3, one call per partition.

**Inputs.**
```
{
  partitionPath,            // stage/... partition file
  partitionName,            // used to build the temp name
  rulesPath, priceSheetPath,
  lookupHandle,
  billingMonth, subscriptionId, runId
}
```

**Outputs.**
```
{
  partitionName,
  tempPath,                 // temp/{subscriptionId}/{billingMonth}/{partitionName}.csv
  rowCount,
  originalTotal,
  correctedTotal,
  payAsYouGoRows,
  reservationRows,
  otherRows,
  lookupMisses
}
```

**Steps.**
1. Load rules and the price sheet into memory. Both are read once per activity.
2. Open the partition file as a stream. Read in chunks (for example 50,000 rows).
3. For each row:
   - If commitment discount ID is present: rebuild effective and amortized cost from the lookup. No 13.5%. If the lookup misses, count it and write the row with the miss flag set. Do not guess.
   - If no commitment discount ID and pricing category is on-demand: apply 13.5% to the retail cost.
   - If no commitment discount ID and another pricing category (for example spot): apply the matching explicit rule.
   - Any row matching no rule: fail the activity. Unknown rows are never passed through silently.
4. Write corrected rows to the temp file in chunks. Accumulate totals as you go.
5. Verify that the temp file's row count matches the number of input rows processed.
6. Return the summary.

**Idempotency.** Temp file name is derived from `partitionName`. A retry overwrites the same temp file. Same input and same rules and same price sheet produce identical output.

**Memory.** Streaming only. Never load a full partition into memory. The price sheet and rules are the only full in-memory structures. Measure peak memory on a real ~1 GB partition during Phase 4; adjust `maxConcurrentActivityFunctions` from that measurement.

**Failure handling.**
- Read or write error: activity fails, framework retries (bounded). A retry overwrites the temp file.
- Unknown row type: fail the activity with the row number and the unmatched field values (not the full row, to keep logs clean).
- Lookup miss: not a failure. Counted in `lookupMisses`. F6 decides whether misses block the swap based on the reconciliation rule.

**Telemetry.** `partition_processed` (partitionName, rowCount, totals, misses, duration). `partition_failed` (partitionName, stage, reason).

**Configuration.** Chunk size; rules path; temp container.

**Tests.**
- Parity: one real partition, output equals notebook output row for row.
- Each correction branch: pay-as-you-go, reservation, spot, unknown category (fails).
- Lookup miss: row written, miss counted, not dropped.
- Retry: run twice on the same partition, identical temp file.
- Memory: peak usage recorded on a full-size partition.

---

## F6: `finalize_activity`

**Purpose.** Reconciles partition summaries against source totals, then either swaps the corrected output into `raw/` and writes the completion marker, or blocks and alerts.

**Trigger.** Called by F3 after all partitions succeed.

**Inputs.** `{subscriptionId, billingMonth, runId, partitionSummaries[], sourceTotals, provisional, overrideApplied}`.

**Outputs.** `{status: swapped | blocked, reason?, rawPath?, markerPath?}`.

**Steps.**
1. Compute sums across partition summaries: row count, original total, corrected total, lookup misses.
2. Reconcile:
   - Summed row count equals source row count (from the manifest).
   - Summed original total equals source original total within the tolerance in config (default: exact match on cents).
   - Corrected total equals the sum of pay-as-you-go corrections, reservation rebuilds, and other rules as reported by partitions. Each category reconciles separately.
   - Lookup misses: zero is required for a clean swap. Any miss blocks unless an override is applied.
3. If reconciliation fails and no override applies:
   - Leave temp files in place.
   - Return `blocked` with the failing check named.
   - Emit `reconciliation_mismatch` with the figures.
4. If reconciliation passes, or an override applies:
   - Move each temp file to its final name under `raw/{subscriptionId}/{billingMonth}/`. The move is a single operation per file (hierarchical namespace). Do not copy then delete.
   - Write a combined summary file next to the output (row counts, totals, provisional flag, run ID, input versions).
   - Write the completion marker `markers/{billingMonth}/{subscriptionId}.complete` with run ID, provisional flag, expected-list version. This is what the downstream Parquet conversion subscribes to. Open item 2 in the design determines whether a per-subscription marker is enough or a month-level marker is needed.
   - Return `swapped`.
5. If an override was applied: emit `override_applied` with approver, reason, and run ID.

**Atomicity.** A swap is per file. If a swap fails partway, the successful files are already in `raw`, so the completion marker is not written and the checkpoint is marked failed. Next run retries the move. Downstream only reacts to the marker, so it never sees a half-swapped month.

**Idempotency.** Moving a temp file that no longer exists (already moved on a previous attempt) is treated as success when the target exists and its run ID matches. Marker writes overwrite.

**Failure handling.**
- Reconciliation mismatch: `blocked`, no swap, alert at highest priority.
- Partial swap failure: marker not written, checkpoint failed, alert.
- Marker write failure after successful swap: retry; if still failing, alert. Output is in `raw` but downstream won't trigger until the marker exists.

**Telemetry.** `reconciliation_passed`, `reconciliation_mismatch` (each check with expected and actual), `swap_completed`, `marker_written`, `override_applied`.

**Configuration.** Reconciliation tolerance; raw and temp container paths; marker path.

**Tests.**
- Clean reconciliation: swap and marker written; raw contains the new files.
- Row count mismatch: blocked, temp preserved, raw unchanged (previous month's output still there).
- Lookup miss with no override: blocked.
- Lookup miss with override: swapped, override event emitted.
- Swap fails on the second file: no marker, checkpoint failed, first file retried successfully on rerun.
- Rerun after a successful swap with the same run ID: idempotent, no duplicate files.

---

## F7: `price_sheet_download` (HTTP or queue trigger)

**Purpose.** Pulls the retail price sheet for a billing month into `reference/prices/`. Called by F4 when the sheet is missing. Triggered by the first-week schedule as well, through the existing download function's own schedule.

**Trigger.** HTTP endpoint or queue message `{billingMonth}`, called by F4. The existing scheduled download function keeps running separately; this plan keeps the same download logic and adds idempotency.

**Inputs.** `{billingMonth}`.

**Outputs.** `reference/prices/{billingMonth}.csv` with version. Status marker `reference/prices/{billingMonth}.status` (`pending | completed | failed`, with timestamp and attempt count).

**Steps.**
1. Check the status marker. If `completed` and the sheet exists, return the existing version. Do not download again.
2. If `pending` and started within the last N minutes, another download is in progress. Return `inProgress` so the caller waits.
3. Otherwise, write the marker as `pending` with a conditional write on its ETag. If the conditional write fails, another caller got there first: return `inProgress`.
4. Download the price sheet. Validate: parses, contains the billing month's effective date, row count within expected bounds.
5. Write the sheet to `reference/prices/{billingMonth}.csv`. Record version.
6. Set the marker to `completed`.
7. On failure: set marker to `failed` with reason and attempt count. Retry up to the configured limit on later calls. Emit `price_sheet_missing` once the limit is reached.

**Idempotency.** Status marker with conditional write guards against duplicate downloads from concurrent daily runs and multiple subscriptions.

**Failure handling.**
- Source unavailable: marker `failed`, caller falls back (F4 handles that).
- Validation failure: marker `failed` with reason. Do not write the sheet.
- Stale `pending` marker (crashed download): treated as abandoned after the timeout, so a later call can take over.

**Telemetry.** `price_sheet_downloaded`, `price_sheet_download_failed` (attempt count, reason), `price_sheet_missing` (after limit).

**Configuration.** Source endpoint and credentials (managed identity or Key Vault); stale-pending timeout; attempt limit.

**Tests.**
- Two concurrent calls for the same month: one download, the other returns `inProgress`.
- Sheet already present: no download.
- Stale pending marker: taken over after timeout.
- Invalid sheet: marker failed, sheet not written.

---

## F8: `alert_sender` (internal helper)

**Purpose.** One place that writes structured events to Application Insights. Alert rules themselves are configured in Azure against these events. Other functions call this instead of logging directly, so event names and fields stay consistent.

**Trigger.** Called in-process by other functions. Not an externally triggered function.

**Inputs.** `{eventName, severity, subscriptionId?, billingMonth?, runId?, fields{}}`.

**Outputs.** One custom event in Application Insights.

**Steps.**
1. Validate the event name against the allowed list in `telemetry/`. Unknown names are logged as `unknown_event` and rejected in development.
2. Attach standard properties: environment, function name, invocation ID.
3. Write the custom event.

**Severity mapping.**
- `reconciliation_mismatch`, `barrier_timeout` past limit, `price_sheet_missing`, `dead_letter_received`: high.
- `run_failed`, `validation_failed`, `lookback_cap_exceeded`: medium.
- `override_applied`: informational, always recorded.
- Everything else: informational.

**Idempotency.** Not required. Duplicate events are acceptable; alert rules use time windows.

**Failure handling.** If Application Insights is unreachable, the helper writes to the function's standard log output and does not fail the caller. Missing telemetry must not block a correction run.

**Tests.**
- Each event name in the allowed list produces an event with the right severity.
- Unknown name is rejected in development, logged in production.
- Telemetry outage does not raise into the caller.

---

## Cross-function checklist

- Every function emits the same run ID and billing month, so one run can be traced end to end in Application Insights.
- No function writes to `raw/` except F6. No function reads `raw/` except downstream consumers.
- No function deletes anything. Deletion is handled only by the lifecycle rule on `temp/`.
- Every failure path either leaves the checkpoint in `failed` with a reason, or dead-letters the event. Nothing fails silently.
- All rule and price sheet versions used by a run are recorded in its checkpoint, so any output can be reproduced.

## Build order for these functions

Follows PLAN.md phases:
- F5 and the shared correction modules first (PLAN Phases 1 and 4), since everything else depends on correct output.
- F2 and the checkpoint helpers (Phases 2 and 3).
- F4, F7 (Phase 5).
- F3 and F6 (Phase 6).
- F1 and F8 (Phase 7), with F8 introduced earlier as soon as the first function needs to log.
