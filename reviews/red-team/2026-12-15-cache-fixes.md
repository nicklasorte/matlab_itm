# Red team review: cache-fixes

- **Date:** 2026-12-15
- **Target:** matlab_itm@c3c80d3, commits since 2026-12-14 (d8281cb to c3c80d3): corrupt tile recovery (`tile_or_fetch_again`, `itm_get_tile` `forget` and full-raster check), decoded-cache race fix (`read_sidecars` retry after 0.5 s, `delete_quietly` warning suppression), `docs/TERRAIN_SPEED_IDEAS.md`. Branch `tiff-tiles` is out of scope.
- **Reviewer:** independent agent (did not write the change; same model family as the drafter, so a human should also look at anything that leaves the repo)
- **Verdict:** ship with fixes
- **Prior review:** none

## Summary

Truncated and zero-filled tiles are caught and never read as data, the side
file retry keeps a good decoded copy through short read failures, and
`delete_quietly` restores the warning state. The main problem is that
`tile_or_fetch_again` deletes a tile after any read error, including a
momentary or permission error on a good tile. A good tile that can't be read
for 0.2 s gets deleted. With downloads off, the run then stops with
`itm:terrain:TileMissing` and the tile is gone for every process that shares
the folder. The side files got a retry for this same kind of error; the tile
itself didn't.

## Findings

### RT-01: A good tile is deleted after one momentary read failure (major) — CONFIRMED

- **Location:** `itm_terrain_elevation_rev1.m:149-180`
  (`tile_or_fetch_again`; the `catch ME` at line 158 takes any error from
  `tile_cache`, and `delete_quietly(file)` at line 170 removes the tile)
- **Evidence:** Setup: a valid copy of `USGS_1_n39w077.tif` in a fresh
  terrain folder under `tempdir`, with no decoded side files. Its read
  permission was removed (`java.io.File.setReadable(false, false)`), and a
  background shell restored it 0.2 s later. Then
  `itm_terrain_elevation_rev1(la, lo, terrain_dir=D, download=false)` ran.
  - Expected: the call reads again after a short wait (as `read_tile` does
    for side files), or fails without deleting a valid file.
  - Actual: warning `itm:terrain:RefetchTile` ("can't be read ... deleting it
    and fetching it again"), then error `itm:terrain:TileMissing`. After the
    call, `isfile(tif)` is false, and the tile became readable again before
    that check.
- **Failure scenario:** An offline compiled server (`download=false`) uses a
  terrain folder shared over the network. The cache-race fix in this same
  scope already treats this as a case where opens fail for a moment. The
  first time a tile is decoded (no side files yet), one failed open deletes
  the shared tile. That run stops with `TileMissing`. Every later process
  that needs the tile then fails too, until someone copies the tile back from
  a connected machine. The same path runs for any other `tile_cache` error
  that doesn't mean corruption, such as running out of memory in
  `readgeoraster` or `griddedInterpolant` on a 1/3 arc-second tile (about
  470 MB decoded). That case wasn't reproduced. With downloads on, the cost
  is one needless download of up to about 370 MB per tile.
- **Suggested fix:** Before treating the tile as bad, read it once more after
  a short wait, as `read_tile` does for side files. Delete only on a read
  error that names a format or data problem, and only when the file is
  readable. With `download=false`, rename the bad file (for example to
  `.bad`) or report it without deleting it, so a transient failure can't
  remove the only copy.
- **Failing test:** not committed. Draft for `tests/test_robustness_rev1.m`,
  following `cache_unreadable_for_a_moment_is_kept`:

  ```matlab
  function tile_unreadable_for_a_moment_is_kept(tc)
      % Expected: z equals z_ref and the tile stays on disk.
      tc.assumeFalse(ispc, 'File permissions work differently on Windows');
      src = tc.cached_tile('USGS_1_n39w077.tif');
      dir_ = tc.tile_folder_with(src);                 % no side files
      [la, lo] = tc.points(38, -77, 200);
      tif = fullfile(dir_, 'usgs3dep', 'USGS_1_n39w077.tif');
      z_ref = itm_terrain_elevation_rev1(la, lo, terrain_dir=dir_, download=false);
      delete(tif + ".zcache"); delete(tif + ".rcache.mat");
      jf = java.io.File(tif);
      tc.assumeTrue(jf.setReadable(false, false));
      tc.addTeardown(@() jf.setReadable(true, false));
      clear functions %#ok<CLFUNC>
      system(sprintf('(sleep 0.2; chmod a+r "%s") > /dev/null 2>&1 &', tif));
      z = itm_terrain_elevation_rev1(la, lo, terrain_dir=dir_, download=false);
      tc.verifyEqual(z, z_ref);
      tc.verifyTrue(isfile(tif), 'a readable tile was deleted');
  end
  ```

  On c3c80d3 the same steps, run inline, raise `itm:terrain:TileMissing`
  and leave no tile on disk.

### RT-02: Three of the new guards have no test (minor) — CONFIRMED

- **Location:** `itm_terrain_elevation_rev1.m:161` (`own` check),
  `private/itm_get_tile.m:124` (full-raster check of a download),
  `itm_terrain_elevation_rev1.m:330` (warning restore in `delete_quietly`)
- **Evidence:** The mutation check made 7 mutants and ran
  `test_robustness_rev1`, `test_itm_geo_rev1`, and `test_limits_rev1` on each.
  These 3 survived:
  - N4, `own = true;`. On a truncated tile placed in the itu_p2001 cache
    (`ITU_P2001_CACHE`), c3c80d3 raises `itm:terrain:BadTile` and keeps the
    file. N4 deletes the other tool's file and raises `TileMissing`. Both
    were run.
  - N6, download check reverted to `georasterinfo(tmp)`, which accepts a cut
    download. No test feeds a bad download.
  - N7, `onCleanup(@() w)`, so the warning is never restored and
    `MATLAB:DELETE:FileNotFound` stays off for the rest of the session.
    No test checks the warning state.

  The real code behaves correctly in each case: see P4 in Checks run for
  N7's guard, and the N4 run above.
- **Failure scenario:** A later edit drops one of these guards, the suite
  stays green, and the next corrupt tile deletes another tool's cache, or a
  partial download gets published, or a session loses a warning.
- **Suggested fix:** Add three tests:
  - A truncated tile in the shared itu_p2001 cache: expect `BadTile`, with
    the file kept.
  - A `websave` stand-in or a local file URL that serves a cut GeoTIFF:
    expect `itm:terrain:BadTile` and no published tile.
  - A check that `warning('query', 'MATLAB:DELETE:FileNotFound')` is
    unchanged after a call that deletes a corrupt side file.
- **Failing test:** none committed. Mutants N4, N6, and N7 are the
  demonstration.

## Checks run

| Check | Result |
|---|---|
| P1: test suite from a fresh `git archive` of c3c80d3 (MATLAB R2025b Update 4; `MATLAB_ITM_TERRAIN_DIR` set to a scratch folder for the call and on the workers, then restored) | 7 of 8 files, 75 tests: all passed. Includes the 2 `Parallel` tests in `test_robustness_rev1` and `concurrent_downloads_share_folder` in `test_itm_geo_rev1`, run on a 2-worker pool. `test_deploy_rev1` not run |
| P1: `checkcode` on `itm_terrain_elevation_rev1.m`, `private/itm_get_tile.m`, `tests/test_robustness_rev1.m` | 0 messages each |
| B1: truncated tile (end cut by 16 B, 1 kB, 100 kB, 2%, 50%), no side files, `download=false` | Every cut raised `TileMissing` after deleting the tile; never read as data. Cutting 1 B read as data, but every value equaled the reference (3,000 points) |
| B1: same-length tile with zeros (4 kB at 50%, second half, last 10%) | Every case detected (`TileMissing`, tile deleted); never read as data |
| B1: transient or permission read failure on a good tile | Deleted (RT-01) |
| P2: mutation check, 7 mutants (each replacement asserted to match once, inside the intended function) | 4 of 7 caught. Caught: N1 (retry removed), N2 (byte-count check dropped), N3 (tile not deleted), N5 (`forget` ignored). Survived: N4, N6, N7 (RT-02) |
| P3: two-process race for B2: one worker toggles read permission on `.rcache.mat`, the other calls `itm_terrain_elevation_rev1` 40 to 60 times (`clear functions` each call) and watches the `.zcache` mtime | Unreadable 0.2 s or 0.4 s, readable 1.0 s, 8 cycles: 0 wrong values, 0 errors, 0 rewrites of the decoded copy. Unreadable 0.8 s (longer than the single 0.5 s retry): 14 rewrites, 0 wrong values. Unreadable 0.2 s, readable 0.25 s (retry lands in the next window): 7 rewrites, 0 wrong values. Values are always right; the decoded copy is rebuilt when failures outlast one retry, as designed |
| B2: truly corrupt side file still replaced | Yes (`truncated_cache_is_detected_and_rewritten` passes; N2 is caught) |
| P4: warning state around `delete_quietly` (exact copy of the function, extracted from the file) | Full `warning` struct identical before and after, with the ID set to `on`, `off`, and `error`, for an existing file, a missing file, and an input that errors. `delete` on a missing file emits `MATLAB:DELETE:FileNotFound` on R2025b, so the suppressed ID is the right one. A different warning in the block (`MATLAB:DELETE:Permission`, read-only folder) still shows |
| P-hygiene: diff and the 10 commit messages in scope, searched for private repo names, `FAA `, `key=`, `AIza`, GMF, user or server paths | None found |

## Not run

- `tests/test_deploy_rev1.m`: it builds the compiled app (MATLAB Compiler),
  which takes longer than the 120 s limit per call. It would show the cache
  changes work under `isdeployed`.
- RT-01 on a real network share, and the out-of-memory case: the
  reproduction used a permission toggle on local APFS. It would show how
  often an open fails on SMB or NFS during a first decode.
- Race between a reader deleting a side file it judged corrupt and a writer
  publishing a new one, on a network folder. Locally, `rename` is atomic,
  and the concurrent-writes test passes.

## Refuted

0 candidate findings dropped.
