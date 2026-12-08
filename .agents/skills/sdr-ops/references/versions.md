# Versions

## DSA's rules

- **Open** (`version open --description TEXT`) requires that the object has been accessioned, isn't already open, and isn't accessioning. The description is required and becomes the version's description. `sdr-ops` sends the user as `opening_user_name`.
- **Close** (`version close`) requires an open version that isn't *assembling* or *accessioning*.
  - "Assembling" means `gisAssemblyWF` has incomplete steps (other than `start-derivative-workflow`) or `assemblyWF` is in progress. An errored `gisDerivativeWF` does **not** block closing.
  - Closing starts `accessionWF` unless `--no-accession` is given.
  - A `--description` given at close replaces the opening description.
  - User versions default to `update_if_existing` on the server; `--user-versions none|new|update|update_if_existing` overrides that.
- **Rename** (`version rename --description TEXT`) replaces an open version's description; DSA returns a 409 if no version is open. `sdr-ops` sends the user as `user_name`.
- **Discard** (`version discard`) requires the head version to be open, not version 1, and the last closed version to have cocina.
  - The open version's cocina is destroyed.
  - DSA's cleanup then removes only `accessionWF`, `assemblyWF`, and `versioningWF` steps for that version, plus the workspace and export directories. Other workflows' steps, e.g. gisDerivativeWF, are left behind; the dry run lists them.
  - DSA makes the last closed version's cocina the head again without validating it. If it no longer validates against the current cocina-models, every read of the object then fails with a 500 "Invalid cocina", so not even a new version can be opened to fix it.
    - This happens when the last closed version predates a remediation that fixed only head versions. E.g. the July 2026 GIS mapping fix (dor-services-app#6010, cocina-models#1123) fixed the open version of objects that had one, and left the closed version before it with language source code `ISO639-2` (bc641kr2427, 2026-12-08).
  - **The restore check**: `version discard` fetches the version it would restore (`GET /v1/objects/:id/versions/:version`, which hands back invalid cocina instead of failing) and builds it with `Cocina::Models.build(hash, validate: true)`.
    - The dry run's `details` show `restores_valid_cocina`: `true`, `false`, or `null` if the version couldn't be loaded. Unless it's `true`, `restore_validation_error` gives the reason.
    - With `--execute`, an item whose restored version is invalid or couldn't be checked is `skipped`, with a message naming the error, and nothing is discarded.
    - `--allow-invalid-restore` (`versions.discard(druid, allow_invalid_restore: true)` in scripts) discards anyway, and the ledger row records the flag. Pass it only when the user has decided to accept an unreadable object, e.g. because DSA-side remediation of that version will follow right away. Otherwise the alternatives are to fix the old version on the DSA side first, or to keep the open version and correct it.
  - Discarding is the closest thing to "roll back an open version". Confirm each one with the user. require an open version** (DSA returns a 500 otherwise).

## How sdr-ops handles versions

- Content changes (`files …`, `collection …`) happen only in a version opened **by this run**, as recorded in `<run>/ledger.jsonl`.
  - `--open "<description>"` opens one, makes the change, and closes it.
  - `--keep-open` leaves it open for more changes or a workflow. Later commands with the same `--run` can keep using it.
- If the object already has an open version this run didn't open, the item is `stopped` with that version's number, description, and who opened it (from the `version_open` event).
  - That version is never reused or closed implicitly: it most likely has nothing to do with the change at hand, and may need a different description.
  - What to do about it is the user's decision: `version close` (keeping its description), `version discard`, or finishing or skipping the workflow running in it (see [workflows.md](workflows.md)).
- `version close` and `version discard` act on whatever version is open, whoever opened it. Their output shows its description and who opened it.
- `version adopt DRUID... --opened-by WHO --description TEXT` (`versions.adopt(druid, opened_by:, description:)` in scripts, where `description:` can be a Regexp) makes someone else's open version count as this run's, so content changes can be made in it. It refuses unless the version's opener and description both match, and the ledger records the adoption so later passes see the version as the run's own. Use it only when the user has decided that version should be finished rather than closed or discarded as is (e.g. a migration's version whose files need correcting before it can close).
- `version rename DRUID... --description TEXT` (`versions.rename(druid, description:)` in scripts) changes an open version's description while it is still open: use it when the work in a version grows beyond what it was opened for, especially when whatever closes it passes no description (e.g. gisDerivativeWF's `start-accession-workflow`), so renaming at close isn't possible.
  - Like content changes, it needs an open version this run opened or adopted; otherwise the item is `stopped` (or `skipped` if nothing is open). Ownership is by version number, so a renamed version stays the run's own.
  - It's a no-op (`skipped`) when the description already matches. The ledger row's `before`/`after` show the old and new description, and later calls on the same item see the new one.

## Audit trail

DSA records these on its own, attributed to the user:
- `version_open` and `version_close` events (who, version, description);
- `update` events for every cocina change (who, description, the full submitted cocina);
- `version_discard`.

Because the token's subject is the user, DSA also adds `invoked_by` to each event. `sdr-ops` adds no events of its own; the run ledger ties a batch together.

## Descriptions

Version descriptions should say what changed, e.g. "Add code page file", "Regenerate derivatives", "Remove preview.jpg". The `--reason` (plus `--ticket`) is recorded on each cocina update; it defaults to the version description.
