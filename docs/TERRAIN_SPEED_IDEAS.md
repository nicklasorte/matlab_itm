# Terrain reads: where the time goes and how to speed them up

DRAFT. December 14, 2026.

**Finding:** in a large point-to-point run, reading terrain tiles is about
96 percent of the path loss time. The ITM calculation is under 1 percent.
Each call loads whole 1-degree tiles (52 MB decoded) to sample a thin strip
of each. We don't have to load the whole file: USGS 3DEP GeoTIFFs are
stored in 512-by-512 internal tiles, and one can be read on its own.

## What was measured

A run of 65,800 paths with a mean length of about 840 km, 100 m profile
spacing, 4 workers, tiles on an external SSD (about 840 MB/s). Profiled on
two receivers' paths (336 paths), MATLAB R2025b:

| Part of the call | Share of time |
| --- | --- |
| Reading decoded tiles (`read_sidecars`, 52 MB each, about 370 per receiver) | About 96 percent |
| Tile geometry (`.rcache.mat` loads, raster reference objects) | About 3 percent |
| ITM, profile geometry (`reckon`), everything else | About 1 percent |

A worker keeps 2 GB of tiles in memory (about 38). A long path crosses
more tiles than that, so tiles are read again for almost every receiver.
On a hard drive (80 MB/s) one receiver took about 3.5 minutes.

One USGS 3DEP 1 arc-second tile (`USGS_1_n39w077.tif`):

| Read | Time | Bytes |
| --- | --- | --- |
| `readgeoraster`, whole tile | 199 ms | 46 MB compressed, 52 MB decoded |
| `Tiff.readEncodedTile`, one 512-by-512 internal tile | 3.6 ms | 1 MB decoded |

The internal tile's values equal the matching block of `readgeoraster`
output exactly (`isequaln`). The file is tiled 512 by 512, 64 internal
tiles, LZW compression (code 5).

## Result: reading internal tiles was slower (December 14, 2026)

Idea 1 below was built and tested on branch `tiff-tiles` (6 new tests,
full suite passing, elevations bit-for-bit identical on real paths). It
was not merged, because it was slower than the whole-tile read from the
decoded copy:

| Test (SSD free, about 840 MB/s) | Current code | Internal tiles |
| --- | --- | --- |
| 2 long-path receivers, one process, one after the other | 43 s | 49 s |
| 4 long-path receivers, 4 processes at once | 55 s | 65 s |

Each internal tile read took about 6 ms (LZW decode), and a long path
needs about 5 per 1-degree tile, so about 30 ms per tile against about
57 ms to read the whole 52 MB decoded copy at SSD speed. The savings were
smaller than the cost of the tiles that still needed a whole read (over 30
percent of their internal tiles) plus the geometry lookups. Reading the
decoded copy straight from a fast SSD is already close to the best for
this access pattern.

What did help: an SSD instead of a hard drive (about 10 times), and not
running other disk-heavy jobs during a run. With the SSD free, 4 workers
do a long-path receiver in about 46 s, so 357 receivers take about
70 minutes.

## Ideas, ranked by expected time saved (before the measurement above)

1. **Read only the internal GeoTIFF tiles a path needs.** For each tile
   file, find the 512-by-512 internal tiles the points fall in (and the
   neighbor cells the interpolation uses), read them with
   `Tiff.readEncodedTile`, place them in a tile-sized array, and evaluate
   the same interpolant. A straight path through a 1-degree tile
   touches about 8 to 15 of its 64 internal tiles (8 along a row, up to
   15 on a diagonal), so this reads an eighth to a quarter of the data,
   and nothing has to be written: no decoded copies (52 MB per tile) at
   all. Apply the same missing-value and `Z < -1000` rules as now. Keep
   the whole-tile read when the points need most of the tile. Check
   Copernicus tiles the same way before relying on it for them.
2. **Blocked decoded copy (branch `tile-window`).** Done and tested: a
   second decoded copy in 128-by-128 blocks (`.zblk128`), read block by
   block. Bit-identical on two real receivers (336 paths) and in 5 unit
   tests, 13 times fewer bytes read. Costs a second decoded copy (55 GB
   for the lower 48). Idea 1 does the same without the extra disk, so
   prefer it; keep this branch as the fallback for sources that aren't
   internally tiled.
3. **Keep terrain profiles, not just path loss.** Profiles depend only
   on the end points, spacing, and terrain source, not on ITM settings. A
   profile cache keyed by those would let a rerun with a new reliability,
   climate, or frequency skip terrain entirely.
4. **Order the work by geography.** Give each worker receivers that are
   near each other, so the tiles it holds in memory are reused across
   receivers instead of read again.
5. **Remember tile geometry once per session.** About 3 percent of the
   time goes to loading `.rcache.mat` files and rebuilding raster
   reference objects; a session cache of the few numbers the sampler
   needs (limits, cell size, size) removes it. Done on branch
   `tile-window` (`tile_meta`).
6. **More tile memory when RAM allows.** `MATLAB_ITM_TILE_CACHE_GB`
   raises the 2 GB per worker. Helps short paths more than long ones.
7. **Local disk on servers.** Tiles read over a network drive are slower
   than on a local SSD; copy the tile folder to local disk on each server
   or point `MATLAB_ITM_TERRAIN_DIR` at a local copy.

## Rules for any change

- Elevations, path loss, takeoff angles, and mode must match the current
  code bit for bit (`isequaln`) on real paths and on tile edges and
  corners.
- Write the test first and show it fails; keep the whole-tile read as the
  fallback.
