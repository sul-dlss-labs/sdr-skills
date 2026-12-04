# frozen_string_literal: true

# <What this script does and why, and the ticket it's for.>
#
# Re-run the same command (same input, same --run directory) until every item reports `done`. Each pass works out
# where each item is from SDR (and this run's ledger), takes at most one step, and reports the item's stage. A dry run
# changes nothing, so it doubles as the status check.
#   1. changed   <the exact state that needs the change> → <the change>
#   2. waiting   <the workflows that run after it>
#   3. done      <what confirms the change worked>
# Anything else is skipped with the reason; a workflow error stops the item.
#
# Input: <the CSV columns: druid, plus whatever decisions the user approved>
# Run (dry run, a pilot with the same --limit on every pass, then the rest):
#   sdr-ops --env stage --run <run dir> --reason "<what changed>" --ticket <ticket> run <this script> <input.csv>
#   … --execute --limit 2
#   … --execute
require 'sdr_ops'

DESCRIPTION = '<Version description>'

SdrOps.batch(ARGV.fetch(0)) do |row, sdr|
  druid = row.fetch('druid')
  state = sdr.state(druid, refresh: true)
  next sdr.stage(druid, 'waiting', version: state.version, for: 'accessioning') if state.accessioning

  # 2–3. The change is already in SDR (look for it there, not in a local file): report progress, change nothing.
  # <e.g. state.cocina has the new file; for a change SDR doesn't show afterwards, sdr.ledger.done?(druid, …)>
  changed = false
  if changed
    waiting = sdr.workflows.pending(druid, %w[accessionWF preservationIngestWF])
    next sdr.stage(druid, 'waiting', version: state.version, for: waiting) if waiting.any?

    # <Confirm the result, e.g. the new file is in cocina; raise SdrOps::Error if it isn't.>
    next sdr.stage(druid, 'done', version: state.version)
  end

  # 1. Only the exact state the change is for. Anything else is for a person to look at.
  # raise SdrOps::Skip, "#{druid}: <what's different>" unless <the expected state>

  sdr.versions.open(druid, description: DESCRIPTION) do
    # Content changes go here, e.g.:
    # sdr.files.add(druid, filename: '...', content: row.fetch('...'), like: '...')
  end
  sdr.stage(druid, 'changed', version: state.version) # open and close update the state in place
end
