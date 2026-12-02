# Undoing one merge on Argon 2.13.2 after other writes have landed: a transcript

Not a benchmark. This is a run of the published CLI (`npm install -g argonctl@2.13.2`) against MongoDB 7.0.48, produced by `scripts/merge_undo_walkthrough_docker.sh 2.13.2 <dir>`.

**What ran:**
- `argonctl@2.13.2` from npm in a `node:24-bookworm` container on linux/arm64. The SHA-256 of its `argon-bin`, printed at the top of the transcript, equals the `argon-linux-arm64` line of the v2.13.2 release's `SHA256SUMS`.
- MongoDB 7.0.48 as a one-member replica set without access control. Nothing is published on the host's ports.
- `shop.products`, 200 documents with string `_id`s `p-000` to `p-199`, imported into project `shop`. Prices are in cents.
- `main` is checked out and captured by `argon watch` for the whole run. Both sandboxes are created with `--watch`.

**What it shows:**
- A sandbox's merge of seven changes (five updates, one insert, one delete) is applied to the checked-out `main`.
- `main` then receives an application's writes (two stock updates, one of them to a document the merge changed, and a new order) and a second sandbox's merge of five changes.
- `argon merge list -o json` reports `merge_from_lsn`, `merge_lsn` and `merge_changes` for each applied plan.
- `argon undo --from-lsn <the merge's LSN> --dry-run` plans to revert 14 documents: the merge's seven, the application's order and stock update, and the second merge's five.
- `argon undo --merge <plan-id>` plans six of the merge's seven documents and applies them: five restored, one deleted. The seventh, which the application wrote to afterwards, is reported as a conflict and skipped, and keeps the merged price until it is corrected by hand.
- The second merge's documents, the application's stock updates and the order are unchanged by the undo.
- Running the same undo a second time reverts nothing: every document is reported as modified since the merge.
- A sandbox created afterwards reads the corrected `main`.
- The first sandbox still holds its changes. A new merge preview from it offers six changes and one conflict.

**Files:**
- `transcript.txt`: every command and its output. The CLI's `WAL Monitor: Started/Stopped health monitoring` log lines are left out. Waits of four seconds between a write and the command that reads capture's record of it are not shown.
- `watch-main.log`: the output of `argon watch` on `main`.
- `mongod.log.gz`: the server log for the run.

**Not covered:** undoing a merge into a branch that is not checked out; the refusal while capture has not recorded the whole merge; plans applied by releases before 2.13.0, which are undone by LSN range; the REST form (`merge_plan_id`); a `main` that follows a source, where `argon undo` is refused and a write-back is undone by another write-back; access control; Atlas; retention having reclaimed the merge's history.
