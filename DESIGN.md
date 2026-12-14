# DESIGN: Azure FOCUS Cost Correction Pipeline

Status: design settled for build, with open items listed in section 13.
Companions: PLAN.md (build phases, risks, testing) and FUNCTIONS.md (per-function specification).

## 1. Purpose

Azure Cost Management FOCUS exports for our CSP subscriptions show retail prices. They don't reflect the negotiated 13.5% CSP discount, and reservation usage appears at zero cost in the customer view. This pipeline produces corrected FOCUS output with:

- the 13.5% discount applied to pay-as-you-go rows only,
- reservation and savings plan cost rebuilt from purchase records, with no discount applied,
- every run reconciled before its output is published.

The corrected output replaces hand-run Jupyter notebooks, which are being moved to Azure Functions.

## 2. Context and constraints

- **Billing model:** CSP. The customer tenant sees retail-based costs. Partner-side billing scopes are not available to us.
- **Export scope:** per subscription. Management group exports don't support FOCUS or CSP subscriptions, so that option is ruled out.
- **Subscriptions:** a fixed list, occasionally changed. The list is a versioned config file.
- **Volume:** monthly FOCUS files of about 1 GB per subscription, delivered in partitions.
- **Reservations:** shared across subscriptions. One consolidated reservation transaction log per billing month, covering all subscriptions.
- **Cadence:** exports run daily. Each daily run reprocesses the whole month to date and replaces the previous output.
- **Platform:** Azure Functions on a dedicated plan, Durable Functions, isolated worker model, Event Grid for triggers, Blob Storage with hierarchical namespace, Application Insights for telemetry, medallion layout in the data lake.

## 3. Decisions

| # | Decision | Reason |
|---|---|---|
| D1 | Per-subscription FOCUS exports, not management group | Management group exports don't support FOCUS or CSP subscriptions |
| D2 | Keep the correction as an ETL job, not an AI agent or bot | Same input must always produce the same output; auditable, reconcilable against invoices |
| D3 | Rules are versioned blob files, validated on load | Rules can change without redeploying; a bad rule must never produce quiet wrong numbers |
| D4 | One reservation transaction log per billing month, shared across subscriptions | Reservations span subscriptions; one lookup per month |
| D5 | Upsert reservation rows by (subscription, transaction ID) with ETag-conditional writes | Concurrent subscription manifests can write the same log safely without a lease |
| D6 | Reservation log built before correction for any subscription | A subscription's correction can depend on another subscription's reservation rows |
| D7 | Barrier: all subscriptions on the expected list must have reservation records for the month before correction | Prevents correcting against an incomplete lookup |
| D8 | Lookback across monthly logs, capped at 60 months | A reservation bought earlier keeps generating usage; cap sized to the longest reservation term (confirm for our reservations, section 13) |
| D9 | Durable orchestration per subscription and billing month, deterministic instance ID as the lock | Avoids a separate lease; the instance ID serializes runs for the same month |
| D10 | Pending-run recording on the checkpoint, processed before the orchestrator finishes | A newer manifest arriving during a run must not be dropped |
| D11 | Reconciliation blocks the swap into raw | A mismatch means the numbers may be wrong; the previous good output stays published |
| D12 | Overrides are tied to a run ID, consumed once, and logged | Human approval is possible without silently approving later problems |
| D13 | Temp output is written, then moved to raw in one operation | Downstream never sees half-written or unreconciled output |
| D14 | Completion marker written last; downstream conversion triggers on the marker | Prevents converting a partially swapped month |
| D15 | Price sheet resolved by billing month; missing sheet triggers a download, then a provisional fallback | Early-month manifests can arrive before the sheet |
| D16 | Stage is never deleted, only tiered | Stage is the source of truth; any month must stay reprocessable without re-export |

## 4. Architecture

```
                         Cost Management export
                                   |
                                   v
                     [ stage/ ] untouched FOCUS partitions + manifest
                                   |
                     Event Grid (manifest path, dead-letter on)
                                   |
                                   v
     +-----------------------------------------------------------+
     | F1 on_manifest  (thin trigger)                            |
     |   validate, check checkpoint, start or mark pending       |
     +------------+----------------------------------------------+
                  | enqueue                       | start (instance = sub:month)
                  v                               v
     +------------------------+      +-------------------------------------------+
     | F2 reservation upsert  |      | F3 correction orchestrator (Durable)      |
     |  updates monthly log   |      |  setup -> barrier -> fan-out -> finalize  |
     |  writes done record    |      |  pending check -> continue-as-new         |
     +-----------+------------+      +----+--------------+--------------+--------+
                 |                        |              |              |
                 v                        v              v              v
        reference/reservations/   F4 setup        F5 partitions    F6 finalize
        reference/subscriptions/  (rules, price,   (correct to       (reconcile,
        (done records)             barrier, lookup) temp/)            swap, marker)
                                                                         |
                                          +------------------------------+
                                          v                              v
                                   raw/ (corrected)              markers/ (complete)
                                          |                              |
                                          v                              v
                              standardized/ Parquet  <---- Event Grid on marker
                                   (existing downstream job)
```

Supporting functions:
- **F7 price_sheet_download**: idempotent retrieval of the billing month's retail price sheet, with a status marker.
- **F8 alert_sender**: the only path to Application Insights custom events, so event names stay consistent with alert rules.

## 5. Containers and layout

| Container | Contents | Written by | Read by | Lifecycle |
|---|---|---|---|---|
| `stage` | Untouched FOCUS exports and manifests | Cost Management export | F1, F5 | Tier to cool after 60 days since last access; never deleted |
| `temp` | Corrected partition files from a run, pending swap | F5 | F6 | Delete 14 days after last modification |
| `raw` | Corrected output, one set per subscription and month | F6 | Standardized conversion | Not managed by lifecycle |
| `standardized` | Parquet, replaced by month | Existing downstream job | Downstream | Downstream |
| `reference` | Rules, price sheets, reservation logs, expected list, done records, status markers | F2, F4, F7, config owners | F2, F4, F5 | Not managed by lifecycle |
| `markers` | Completion markers | F6 | Event Grid to downstream | Not managed by lifecycle |

Path conventions:
- `raw/{subscriptionId}/{billingMonth}/`
- `temp/{subscriptionId}/{billingMonth}/{partitionName}.csv`
- `reference/rules/{ruleFile}`
- `reference/prices/{billingMonth}.csv` and `.status`
- `reference/reservations/{billingMonth}.csv`
- `reference/subscriptions/expected.json` (versioned)
- `reference/subscriptions/{billingMonth}/{subscriptionId}.done`
- `markers/{billingMonth}/{subscriptionId}.complete`

Container names are placeholders until finalized (open item 4).

## 6. Correction rules

Applied per row of a FOCUS partition.

| Row type | Test | Treatment |
|---|---|---|
| Pay-as-you-go | No commitment discount ID; pricing category on-demand | Apply 13.5% to retail cost |
| Reservation | Commitment discount ID present (reservation) | Rebuild effective and amortized cost from the reservation lookup; no 13.5% |
| Savings plan | Commitment discount ID present (savings plan) | Rebuild from the lookup; no 13.5% |
| Spot and other pricing categories | No commitment discount ID; non-standard category | Explicit rule from the rules file |
| Unmatched | Matches no rule | Fail the partition activity. Never pass through silently. |

Rules:
- Rules are versioned files in `reference/rules/`. Each run loads them once and records their versions.
- Validation on load: each file parses; required fields are present; discount rates fall in [0, 1]; no two rules conflict on the same match condition. Any failure stops the run.
- No fallback to a previous rule set. A run uses exactly one rule set, recorded in its checkpoint.
- The 13.5% discount is a rule value, not a constant in code, so a renegotiated rate is a file change.

A lookup miss (a commitment discount ID with no matching reservation record in any month within the cap) is written to output with a miss flag and counted. A miss blocks the swap unless overridden (section 10).

## 7. Reservation transaction log

- One log per billing month: `reference/reservations/{billingMonth}.csv`, covering all subscriptions.
- Rows keyed by (subscriptionId, transactionId).
- A subscription's manifest triggers F2, which removes that subscription's existing rows for the month and inserts the new set.
- Writes are conditional on the blob's ETag. A conflict re-reads the log and retries with bounded backoff.
- Each subscription's completion record (`.done`) is written after its rows are in the log. The record carries the run ID and the log's ETag after the write.

**Lookback.** A reservation purchase lives in the month it was bought. Usage in later months must find it. The lookup checks the current month's log first, then walks backward month by month until it finds the transaction ID or reaches the 60-month cap. A miss beyond the cap raises `lookback_cap_exceeded`. Every log read is recorded by version in the checkpoint, so a run can be reproduced.

**Only the current month is subject to the barrier.** Older logs are closed. They are read-only in practice and may be moved to a cooler tier after the month closes (optional).

## 8. Barrier

Reservations can be shared across subscriptions, so one subscription's correction can depend on rows another subscription's run writes. The barrier prevents a correction from starting with an incomplete lookup.

- The expected subscription list is `reference/subscriptions/expected.json`, versioned. Its version is recorded in each checkpoint.
- Before correction, every subscription on the list must have a `.done` record for the billing month.
- If any are missing, the orchestrator waits on a durable timer and rechecks.
- After about one day, `barrier_timeout` fires. An operator either keeps waiting or proceeds with an override. Proceeding produces a provisional output, marked and flagged for reprocessing.
- A subscription added to the list becomes a new requirement. A removed subscription stops blocking. Both take effect on the next run.

## 9. Orchestration and run lifecycle

### 9.1 Identity and locking

- Orchestration instance ID: `{subscriptionId}:{billingMonth}`. Durable's deterministic instance ID is the lock. No blob lease is used.
- Starting a run when one is already running for the same ID is refused. F1 handles this case by recording the new run as pending.

### 9.2 Checkpoint

Keyed by (subscriptionId, billingMonth). Stored as a blob with ETag-conditional writes. Fields:

- latest run ID; pending run ID (nullable)
- status: started | completed | failed; timestamp; failure stage and reason
- input versions: rules, price sheet, reservation logs (each month read), expected list
- provisional flag and reason
- reprocess-next-day flag
- override: approver, time, reason, run ID (cleared after use)

### 9.3 Run stages

1. **Trigger (F1).** Validate the manifest. Ignore duplicates of the latest completed run. Start the orchestration, or record a pending run ID if one is running.
2. **Reservation log (F2).** Upsert the subscription's reservation rows and write the `.done` record.
3. **Setup (F4).** Load and validate rules; resolve the price sheet; read the expected list; compute barrier state; initialize the lookup; return paths and versions only.
4. **Barrier.** Wait until all expected subscriptions have `.done` records for the month, or until an override or a provisional decision applies.
5. **Fan-out (F5).** One activity per partition. Stream, correct, write to `temp/`, return a summary (row count, original total, corrected total, per-category counts, lookup misses).
6. **Finalize (F6).** Reconcile; on success, move temp files to raw in one operation per file, write the summary, then the completion marker. On failure, block, leave temp, alert.
7. **Pending check.** If a newer run ID is pending, clear it and continue-as-new with that run. Otherwise finish.

Orchestrator rules: no clock, random, or direct I/O in orchestrator code; activities carry all work; payloads carry paths and summaries, never data.

## 10. Reconciliation and overrides

Reconciliation compares the partition summaries against the source manifest's totals:

- Row count: summed rows equal source rows.
- Original total: summed original cost equals the source original cost (tolerance set in config; default exact to the cent).
- Corrected totals by category: pay-as-you-go, reservation, savings plan, other each reconcile against their own partition figures.
- Lookup misses: must be zero for a clean swap.

Outcomes:
- **All checks pass:** swap to raw, write summary, write marker, checkpoint completed.
- **Any check fails:** block the swap, leave temp files for inspection, checkpoint failed with the failing check named, high-priority alert. The previous good output in raw is untouched.

**Override.** An operator may approve a specific blocked run by setting an override on the checkpoint. The override is valid only for its run ID, is consumed by the next run that uses it, clears itself afterward, and emits `override_applied` with approver, time, and reason. An override for a later run ID does nothing.

## 11. Price sheet

- The retail price sheet is named by billing month and resolved exactly. February usage uses February's sheet, never the most recent one by default.
- A separate function writes the sheet during the first week of each month. Early-month manifests can arrive before it.
- If the sheet is missing when a run starts: F4 calls F7 and waits with a timeout. F7 is idempotent and guarded by a status marker, so concurrent daily runs don't start duplicate downloads.
- If the download fails or times out: fall back to the most recent prior sheet, mark the run provisional, set the reprocess-next-day flag. The next day's run retries and, once the real sheet is present, replaces the provisional output.
- If the sheet is still missing after a few days: alert.
- Provisional output is marked in its summary and in the completion marker, so downstream can distinguish it from final output.

## 12. Medallion handoff and downstream

- **Stage:** untouched exports. Owned by the Cost Management export.
- **Raw:** corrected output. Owned by this pipeline. Written only by F6 after reconciliation passes.
- **Standardized:** Parquet, converted from raw. The existing downstream job replaces each month's Parquet rather than appending, so daily reprocessing doesn't double-count.
- **Curated and beyond:** downstream, out of scope for this design.

Handoff rules:
- The swap into raw is the only trigger for downstream work. A blocked run never reaches downstream.
- The completion marker, written after the last partition lands, is what downstream subscribes to. Per-file events would trigger the conversion once per partition, possibly mid-swap.
- If the account has hierarchical namespace enabled, the blob-created subscription filters on FlushWithClose so events fire only for fully committed blobs.
- The marker carries run ID, provisional flag, and the expected-list version.

Open item 2 decides whether the existing conversion needs the marker or already waits on a month-level trigger.

## 13. Lifecycle policy

Applied to the storage account. Container names are placeholders.

```json
{
  "rules": [
    {
      "name": "expire-failed-run-temp",
      "enabled": true,
      "type": "Lifecycle",
      "definition": {
        "filters": {
          "blobTypes": [ "blockBlob" ],
          "prefixMatch": [ "temp/" ]
        },
        "actions": {
          "baseBlob": {
            "delete": { "daysAfterModificationGreaterThan": 14 }
          }
        }
      }
    },
    {
      "name": "cool-idle-stage",
      "enabled": true,
      "type": "Lifecycle",
      "definition": {
        "filters": {
          "blobTypes": [ "blockBlob" ],
          "prefixMatch": [ "stage/" ]
        },
        "actions": {
          "baseBlob": {
            "enableAutoTierToHotFromCool": true,
            "tierToCool": { "daysAfterLastAccessTimeGreaterThan": 60 }
          }
        }
      }
    }
  ]
}
```

Notes:
- Access time tracking must be enabled on the account for the stage rule to work.
- Temp deletion is scoped to `temp/` only. Raw, reference, markers, and stage are never deleted by lifecycle.
- The auto-return-to-hot setting moves a cooled blob back to hot on access, at most once per 30 days. A reprocessed month returns to hot.
- Cool-tier early-deletion fees apply only if a blob is deleted, overwritten, or moved within 30 days of entering cool. Tiering an old stage file costs nothing extra; rewriting a stage file within that window does.
- Lifecycle policies are replaced in full. When rules are added, resubmit the whole policy.

## 14. Security and identity

- Functions use managed identity for storage, Event Grid, and Application Insights access. No keys or connection strings in code.
- F7's price source credentials, if any, are held in Key Vault.
- Least privilege: F1 and F2 need read on stage and read/write on reference reservations; F5 needs read on stage and rules and write on temp; F6 needs read/write on temp, write on raw and markers; F4 and F3 need read on reference.
- Only F6 writes to raw. Only F6 writes markers. Nothing except lifecycle deletes.
- Override entries are written by an operator path, not by any function. Each override is audited by event.

## 15. Alerting and observability

Application Insights custom events, all emitted through F8:

| Event | Severity | Meaning |
|---|---|---|
| `reconciliation_mismatch` | High | Swap blocked; numbers may be wrong |
| `validation_failed` | Medium | Rules, manifest, or input rejected |
| `run_failed` | Medium | A run failed at a named stage |
| `barrier_timeout` | High after ~1 day | Subscription data missing; operator decision needed |
| `price_sheet_missing` | High after retry window | Sheet not available |
| `price_sheet_fallback` | Informational | Provisional run |
| `lookback_cap_exceeded` | Medium | Reservation not found within 60 months |
| `override_applied` | Informational, always recorded | Human approval used |
| `dead_letter_received` | High | An Event Grid event never reached F1 |
| `run_stalled` | High | Manifest arrived, no completed checkpoint within a few hours |
| `run_succeeded` | Informational | Run completed and swapped |

Alert rules are configured in Azure against these event names. Every event carries subscription, billing month, and run ID so a single run can be traced end to end.

## 16. Environments and deployment

- Infrastructure as code for the function app, storage containers and lifecycle policy, Event Grid subscriptions (manifest, marker, dead-letter), and alert rules.
- Non-production environment mirrors production. The synthetic test month runs end to end there first.
- Production promotion only after parity is confirmed on a real month (section 17).
- Rollback: disable the Event Grid subscription on the manifest path. The notebooks remain available until cutover.

## 17. Migration and parity

1. Build shared correction modules used by both the notebooks and the functions. One rule implementation, not two.
2. Run the functions and the notebooks side by side on one full billing month.
3. Diff corrected output row for row. Every difference is either fixed or explained and accepted in writing.
4. Repeat for a second consecutive month.
5. Stop scheduling the notebooks once two consecutive months match with no unexplained differences. Keep them available until the functions have run cleanly for a full cycle.

## 18. Risks

| Risk | Mitigation |
|---|---|
| Silent wrong numbers | Reconciliation blocks the swap; parity gate before cutover; rules validated on load |
| Concurrent reservation writes lose rows | ETag-conditional upsert with bounded retry; race tests |
| Pending run dropped during a race | Conditional ETag write on the pending record; pending check before finish |
| Duplicate Event Grid deliveries | Deterministic instance ID; run ID comparison on the checkpoint |
| Incomplete lookup from a missing subscription | Barrier on the expected list; timeout alert and operator decision |
| Late price sheet early in the month | Download function with status marker; provisional fallback; daily reprocess |
| Memory pressure on ~1 GB partitions | Streaming; concurrency cap set from measured peak on a real partition |
| Reservation older than the lookback | Lookback cap with alert; cap sized to the longest term (confirm) |
| Half-swapped month reaches downstream | Single move per file; marker written last; downstream triggers only on marker |
| Lifecycle deletes something needed | Delete scoped to `temp/`; stage is tiered, never deleted |
| Override approves the wrong run | Override tied to run ID; consumed once; audited |

## 19. Out of scope

- Management group export design (ruled out, D1).
- Downstream curated and reporting layers.
- Automation that makes correction decisions without a rule. Rules are the only source of correction behavior.

## 20. Open items

1. Confirm hierarchical namespace is enabled on the storage account in the portal. Reported as enabled; not yet verified.
2. Confirm whether the existing Parquet conversion fires per file or on a single month-level trigger. If per file, the completion marker in section 12 is required.
3. Confirm how the lifecycle delete rule treats empty directories left under `temp/`.
4. Replace placeholder container names in the lifecycle policy and app settings.
5. Confirm the reservation terms in use and set the lookback cap accordingly (60 months is sized to the longest term).
6. Confirm the reconciliation tolerance for original cost (default: exact to the cent).
7. Confirm the implementation language (Python or C#).

## 21. Sources

- [Lifecycle management policy structure](https://learn.microsoft.com/azure/storage/blobs/lifecycle-management-policy-structure)
- [Lifecycle policies that transition blobs between tiers](https://learn.microsoft.com/azure/storage/blobs/lifecycle-management-policy-access-tiers)
- [Access tiers for blob data](https://learn.microsoft.com/azure/storage/blobs/access-tiers-overview)
- [Move-AzDataLakeGen2Item](https://learn.microsoft.com/powershell/module/az.storage/move-azdatalakegen2item?view=azps-17.1.0)
- [Reacting to Blob storage events](https://learn.microsoft.com/azure/storage/blobs/storage-blob-event-overview)
- [Azure Blob Storage as an Event Grid source](https://learn.microsoft.com/azure/event-grid/event-schema-blob-storage)
- [Singleton orchestrators in Durable Task](https://learn.microsoft.com/azure/durable-task/common/durable-task-singletons)
- [Eternal orchestrations](https://learn.microsoft.com/azure/durable-task/common/durable-task-eternal-orchestrations)
- [Durable Functions settings in host.json](https://learn.microsoft.com/azure/durable-task/durable-functions/durable-functions-host-json-settings)
- [Event Grid message delivery and retry](https://learn.microsoft.com/azure/event-grid/delivery-and-retry)
- [What are Azure Reservations?](https://learn.microsoft.com/azure/cost-management-billing/reservations/save-compute-costs-reservations)
