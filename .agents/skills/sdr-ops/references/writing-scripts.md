# Writing one-off scripts

Task-specific remediation is a small script you generate in the run directory, not a new command in this skill. Ruby scripts run with `sdr-ops run` and use the library; analysis in other languages (e.g. Python over downloaded files) just runs locally and reads and writes files in the run directory.

```
sdr-ops --env stage --run ~/sdr-ops-runs/2026-11-gis-1134 --reason "Add code page file" \
  --ticket gis-robot-suite#1134 run add_cpg.rb approved.csv            # dry run: each item's stage, and the plan
sdr-ops … run add_cpg.rb approved.csv --execute --limit 3            # pilot: moves those items one step
sdr-ops … run add_cpg.rb approved.csv --execute --limit 3            # later: the same command again
```

Global flags (`--env`, `--execute`, `--limit`, `--reason`, …) can go before or after the script name; other arguments are passed to the script in `ARGV`.

## Every script can be re-run

Every script you generate must be safe to run again with the same command (same input, same `--run` directory), as often as the user likes:

- Each run reports where every item is.
- With `--execute`, each item moves forward at most one step.
- Once an item is finished, re-running only reports it as `done`.

A dry run changes nothing, so running without `--execute` is the status check: it shows each item's stage and what the next `--execute` would do. Never make a script wait or poll (no `sleep` loops); the user re-runs it instead. The same command makes the change and then reports its progress, so there's no separate checking script.

Read-only scripts (surveys, scans, checks) already qualify. They only need to keep their outputs and downloads in the run directory, so a re-run can reuse them.

### Stages

A script that changes SDR moves each item through stages. List them in the script's header (see `templates/one_off.rb`): each stage's name, the exact state that identifies it, and the one action it takes. The list ends with `waiting`, which names what's still running, and a final stage (`done`, `verified`, `accessioned`). The final stage confirms the result itself, e.g. that the new file or the derivatives are in this version's cocina, not just that the workflows finished.

- **Work out the stage from SDR on every pass:** version, `open?`, `own_version?`, workflow step statuses, and cocina. Don't rely on local files for this: they record what was planned, not what happened.
- **Take at most one action per item per pass.** Closing a version or resetting a step starts robots that sdr-ops doesn't wait for, and the next pass picks up from there.
- **Check the most advanced stages first,** so a finished item is only reported.
- **Act only on an exact match.** Check the expected error message, version description, opener, and step statuses. Anything else raises `SdrOps::Skip` saying what's different.
- **Let workflow errors stop the item.** `sdr.workflows.pending` raises `SdrOps::WorkflowError` for them. The exception is an error the script exists to fix (e.g. preservation's "Permission denied"), which gets a stage of its own, checked before `pending`.
- **Report every item once per pass** with `sdr.stage(druid, 'waiting', for: …)`. The batch summary tallies the stages (`stages: done 30, waiting 12`) and warns about items that reported none.

### Telling whether an action already happened

Prefer evidence in SDR: the file is in cocina, the media type has changed, the step has moved on. When SDR can't show it, ask the run's ledger, which records every real action. `sdr.ledger.done?(druid, action, version:, **args)` and `sdr.ledger.actions(…)` match this run's successful rows. `version:` matches the version the action left or acted on, and the other keywords must equal the row's args. Dry-run rows never count, so a dry run sees only what was really done. Some actions need this explicitly:

- **A reset that failed again** looks the same as one that never happened. Before resetting, check `sdr.ledger.done?(druid, 'workflow.set', workflow: 'gisDerivativeWF', step: 'create-derivatives', status: 'waiting', version: state.version)`. If this run already reset that step for this version, raise `SdrOps::Error` ("failed again") rather than resetting forever.
- **Creating objects** (`register`, `clone`): find the earlier object first, from the ledger's `object.register` row with the same `source_id` or by searching for the source ID, before creating another.
- **Two changes in one pass** (e.g. open a version, then run a workflow in it): if the second fails, the next pass must recognise the half-done state ("this run's open version, no workflow yet") as a stage of its own.
- **Changes outside SDR** (files in GIS staging, files rebuilt locally): compare md5s before and after, and treat "already has the new md5" as done.

### Passes, pilots, and approval

- **Approval:** the user approves the header's stage list along with the first dry run. Before an `--execute` pass that would take an action the user hasn't seen in a dry run or pilot yet, dry-run again and show it.
- **Pilots:** use the same `--limit` on every pass, so the same items move forward together (the batch takes the first N rows).
- **Same `--run` directory:** the ledger is how a pass knows which versions this run opened and what it has already done.
- **Workflow errors:** they don't count towards `--max-failures`, so a status pass still reports every item when several are stuck.

## The API

```ruby
require 'sdr_ops'

# Each row is a Hash with a normalized 'druid' plus any other CSV columns.
# `sdr` is the run's context.
SdrOps.batch(ARGV.fetch(0)) do |row, sdr|
  druid = row.fetch('druid')
  cpg = row.fetch('dbf').sub(/\.dbf\z/, '.cpg')
  state = sdr.state(druid, refresh: true)
  next sdr.stage(druid, 'waiting', for: 'accessioning') if state.accessioning

  if state.cocina.structural.contains.flat_map { it.structural.contains }.any? { it.filename == cpg }
    waiting = sdr.workflows.pending(druid, %w[accessionWF preservationIngestWF])
    next sdr.stage(druid, 'waiting', version: state.version, for: waiting) if waiting.any?

    next sdr.stage(druid, 'done', version: state.version)
  end

  sdr.versions.open(druid, description: 'Add code page file') do
    # Changes here happen in the new version, which closes when the block ends
    # (pass keep_open: true to leave it open). If the block raises, it stays open.
    sdr.files.add(druid, filename: cpg, content: row.fetch('codepage'), like: row.fetch('dbf'))
  end
  sdr.stage(druid, 'cpg-added', version: state.version)
end
```

- `SdrOps.batch(input)` handles the input: a CSV or text path, an array of druids, or an array of hashes.
  - It honours `--limit` and stops after `--max-failures` consecutive errors (not counting `SdrOps::WorkflowError`).
  - It records each item as `ok`, `skipped` (raise `SdrOps::Skip, 'why'` to skip one), `stopped` (open version exists), or `error`.
  - It ends with a summary, including a tally of the stages reported. If any item errored, `sdr-ops run` exits 1.
- `sdr.stage(druid, name, **details)` reports an item's stage: it emits `{druid, stage, …}` (nil details dropped) and counts the stage for the summary. Call it once per item per pass.
- `sdr.versions`: `open(druid, description:, keep_open: false) { |state| … }`, `close(druid, description: nil, accession: true, user_versions: nil, lane: nil)`, `discard(druid, allow_invalid_restore: false)`, `adopt(druid, opened_by:, description:)`, `rename(druid, description:)` (the run's open version).
- `sdr.files`:
  - `add(druid, path: | content:, filename:, like:, file_set:, new_file_set:, file_set_type:, mimetype:, use:, preserve:, shelve:, publish:, access_from_object:, access:, sdr_generated_text:)` — `access:` is a file access hash (e.g. `{ view: 'world', download: 'world' }`); `file_set_type:` takes short names (`object`, `preview`, `image`, `file`, …)
  - `replace(druid, filename, path: | content:, mimetype:)`
  - `remove(druid, [filenames], drop_empty_file_sets:)`
  - `set(druid, filename, …)`
  - `move(druid, [filenames], to:, from: [file sets], position:, drop_empty_file_sets:)`
  - `fetch(druid, [filenames], source:, version:, to:)`
  - `list(druid, workspace:)`
- `sdr.file_sets`: `list(druid)`, `add(druid, label:, type:, position:)`, `update(druid, file_set, label:, type:)`, `remove(druid, [file sets], with_files:)`, `order(druid, [file sets])`; file sets are IDs or labels.
- `sdr.workflows`: `run(druid, wf, version:, lane:)`, `set(druid, wf, step, status, expect:, note:)`, `reset(druid, wf, step)`, `skip_all(druid, wf, note:)`, `check(druid, 'WF:complete')` (returns a hash), `pending(druid, [workflows])` (what the current version still waits on, e.g. `["accessionWF:shelve (queued)"]`; empty once all are complete; raises `SdrOps::WorkflowError` on an errored step).
- `sdr.collections`: `add(druid, collection)`, `remove(druid, collection)`.
- `sdr.registration.register(apo:, title: | description:, geographic:, source_id:, type:, collection:, tags:, view:, download:, accession:)`, where `description:` is a full cocina description hash (e.g. copied from another object, minus `purl`), returns the new druid (nil in a dry run). The run owns the new object's version 1, so `sdr.files.add` can follow before `sdr.versions.close`.
- `sdr.cloner.clone_from(druid, apo:, from: 'prod', source: 'public', collection:, tags:, skip_unavailable:, keep_open:)` returns the clone's druid (stage or qa only).
- `sdr.read` (read-only):
  - `status(druid)`
  - `cocina(druid, version:, public:)` — the cocina as a hash; `public: true` reads purl's copy
  - `public_cocina(druid)`
  - `files(druid)`
  - `workflows(druid, workflow:, version:)`
  - `events(druid, types:)`
- `sdr.find.run(source:, workflow:, step:, status:, error_match:, content_type:, collection:, facets:, fields:)` returns row hashes.
- `sdr.state(druid)` is the working copy: `.cocina` (a Cocina model with lock), `.version`, `.open?`, `.accessioning`, `.description`, `.own_version?`. `sdr.transport` moves files: `get_file`, `put_file`, `remote_md5`.
- `sdr.ledger.done?(druid, action, version:, **args)` / `actions(…)`: this run's real, successful actions (see [Telling whether an action already happened](#telling-whether-an-action-already-happened)). Actions are named as in the ledger: `version.open`, `workflow.set` (resets are `status: 'waiting'`), `workflow.run`, `workflow.skip_all`, `files.add`, ….
- `sdr.output.emit(hash)` prints a result row; `sdr.output.info('…')` prints a message. Use these rather than `puts`, so output stays parseable.
- `sdr.execute?` / `sdr.dry_run?`, `sdr.run_dir`, `sdr.as`.

Every library call follows the same rules as the commands: in a dry run nothing changes, but planned changes are applied to `sdr.state(druid)`, so later calls in the same item see them. Content changes need a version this run opened. Fresh state is read before each change.

## Guidelines

- Keep scripts short: read inputs, work out each item's stage, call the library, report the stage. Put the decisions (e.g. which encoding each object gets) in an input file the user has reviewed and approved, not in the script.
- Don't call `Dor::Services::Client` directly for anything the library does: you'd bypass dry runs, attribution, and the open-version rule. Reads the library doesn't cover are fine through `sdr.client` (a configured `Dor::Services::Client`).
- Never print or log `sdr.client`'s configuration or any token.
- Start from `templates/one_off.rb`: it has the stages, the header, and the progress check.
