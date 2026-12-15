function [z_m, info] = itm_terrain_elevation_rev1(lat_deg, lon_deg, options)
%ITM_TERRAIN_ELEVATION_REV1 Terrain elevation from cached DEM tiles.
%   z_m = ITM_TERRAIN_ELEVATION_REV1(lat_deg, lon_deg) returns the terrain
%   elevation (m above the vertical datum) at each point, by bilinear
%   interpolation of 1 x 1 degree GeoTIFF tiles. Tiles are downloaded once
%   to a local cache folder (or reused from the itu_p2001 cache) and kept
%   in memory up to a size cap.
%
%   Sources (public, no account or key):
%     "usgs3dep"     USGS 3DEP 1 arc-second (~30 m) bare-earth DEM, NAVD88.
%                    Covers the U.S., Puerto Rico, the U.S. Virgin Islands,
%                    Guam, and parts of Canada and Mexico near the border.
%     "usgs3dep13"   USGS 3DEP 1/3 arc-second (~10 m) bare earth. CONUS,
%                    Hawaii, territories. ~370 MB per tile; use with
%                    spacing_m=10 in itm_terrain_profile_rev1.
%     "copernicus"   Copernicus GLO-30 (~30 m) DEM, EGM2008, global. It is a
%                    surface model: it includes buildings and tree canopy.
%     "copernicus90" Copernicus GLO-90 (~90 m), global; fills tiles not
%                    released in GLO-30.
%     "auto"         (default) 3DEP 1 arc-second first, then GLO-30, then
%                    GLO-90 for any point the previous source has no data for.
%   Points with no data in any source are set to 0 m when they are water:
%   inside a tile (no-data cells along coasts) or over sea on the ITU-R
%   P.617 map. A land point that no chosen source covers is an error
%   (itm:terrain:NoCoverage), so a forced single source can't silently
%   read land outside its coverage as sea level.
%
%   Name-value options:
%     source       "auto" (default), "usgs3dep", "usgs3dep13", "copernicus",
%                  or "copernicus90"
%     terrain_dir  Tile cache folder. Default: env MATLAB_ITM_TERRAIN_DIR,
%                  else <cache>/terrain (see itm_setup_rev1)
%     download     Download missing tiles (true). Set false on offline
%                  servers after itm_setup_rev1.
%     cache_gb     Memory for decoded tiles, GB. Default: env
%                  MATLAB_ITM_TILE_CACHE_GB, else 2 (about 38 one-arc-second
%                  tiles). Oldest-used tiles are dropped first.
%     window       When a tile isn't in memory and the points need under
%                  30 percent of its internal tiles (GeoTIFFs stored in
%                  512-by-512 tiles, as USGS 3DEP is), read only those from
%                  the GeoTIFF (true). Same elevations bit for bit; a long
%                  path uses a thin strip of each 1-degree tile, so this
%                  avoids decoding the whole 52 MB tile.
%
%   info returns per-point source codes (0 none/water, 1 3DEP 1",
%   2 GLO-30, 3 GLO-90, 4 3DEP 1/3"), the tile files used, and n_window
%   (tiles sampled from their internal tiles instead of read whole).
%
%   Tile handling adapted from p2001_dem_tile_rev1 and
%   p2001_terrain_profile_rev1 in nicklasorte/itu_p2001.
%
%   See also itm_terrain_profile_rev1, itm_setup_rev1.

arguments
    lat_deg double {mustBeReal, mustBeFinite, mustBeInRange(lat_deg, -90, 90)}
    lon_deg double {mustBeReal, mustBeFinite}
    options.source (1,1) string {mustBeMember(options.source, ["auto", "usgs3dep", "usgs3dep13", "copernicus", "copernicus90"])} = "auto"
    options.terrain_dir (1,1) string = itm_default_terrain_dir()
    options.download (1,1) logical = true
    options.cache_gb (1,1) double {mustBePositive} = default_cache_gb()
    options.window (1,1) logical = true
end

if ~isequal(size(lat_deg), size(lon_deg))
    error('itm:terrain:SizeMismatch', 'lat_deg and lon_deg must be the same size.');
end
sz = size(lat_deg);
lat = lat_deg(:);
lon = mod(lon_deg(:) + 180, 360) - 180;

z = nan(numel(lat), 1);
src = zeros(numel(lat), 1, 'uint8');
in_tile = false(numel(lat), 1);
files = strings(0, 1);
n_window = 0;

code_names = ["usgs3dep", "copernicus", "copernicus90", "usgs3dep13"];
if options.source == "auto"
    order = ["usgs3dep", "copernicus", "copernicus90"];
else
    order = options.source;
end

for s = 1:numel(order)
    todo = isnan(z);
    if ~any(todo)
        break
    end
    [z_s, has_tile, used, n_w] = sample_source(char(order(s)), lat(todo), lon(todo), options);
    n_window = n_window + n_w;
    idx = find(todo);
    in_tile(idx(has_tile)) = true;
    got = ~isnan(z_s);
    z(idx(got)) = z_s(got);
    src(idx(got)) = find(code_names == order(s));
    files = [files; used]; %#ok<AGROW> few tiles per call
end

% No data in any source. Water if inside a tile (coastal no-data cells) or
% sea on the ITU-R P.617 map (0.5 degree, code 0, read as 7 here);
% otherwise land outside the chosen sources' coverage.
no_data = isnan(z);
if any(no_data & ~in_tile)
    open = find(no_data & ~in_tile);
    land = itm_radio_climate_rev1(lat(open), lon(open)) ~= 7;
    if any(land)
        k = open(find(land, 1));
        error('itm:terrain:NoCoverage', ...
            ['%d land points have no %s tile (first at %.4f, %.4f). ' ...
            'Use source "auto" or "copernicus" outside the U.S.'], ...
            nnz(land), strjoin(order, '/'), lat(k), lon(k));
    end
end
z(no_data) = 0;
z_m = reshape(z, sz);
info = struct('source_code', reshape(src, sz), ...
    'source_names', {{'none (0 m, water)', 'USGS 3DEP 1 arc-second', 'Copernicus GLO-30', ...
    'Copernicus GLO-90', 'USGS 3DEP 1/3 arc-second'}}, ...
    'tiles', unique(files(files ~= "")), 'n_window', n_window);
end

function gb = default_cache_gb()
gb = str2double(getenv('MATLAB_ITM_TILE_CACHE_GB'));
if ~(isfinite(gb) && gb > 0)
    gb = 2;
end
end

function [z, has_tile, used, n_window] = sample_source(source, lat, lon, options)
n_window = 0;
z = nan(size(lat));
has_tile = false(size(lat));
tlat = min(floor(lat), 89);
tlon = min(floor(lon), 179);
[keys, ~, which_tile] = unique([tlat, tlon], 'rows');
used = strings(size(keys, 1), 1);
sidecar_dir = fullfile(options.terrain_dir, source);
for k = 1:size(keys, 1)
    file = itm_get_tile(source, keys(k, 1), keys(k, 2), char(options.terrain_dir), options.download);
    used(k) = file;
    if file == ""
        continue
    end
    pick = which_tile == k;
    if options.window
        [z_w, ok] = sample_internal_tiles(file, lat(pick), lon(pick), sidecar_dir, options.cache_gb);
        if ok
            z(pick) = z_w;
            has_tile(pick) = true;
            n_window = n_window + 1;
            continue
        end
    end
    [F, G] = tile_or_fetch_again(file, source, keys(k, 1), keys(k, 2), sidecar_dir, options);
    has_tile(pick) = true;
    % Clamp into the raster limits: Copernicus tiles stop one posting
    % short of their east and south edges; the sliver is under a pixel.
    la = min(max(lat(pick), G.lat_lim(1)), G.lat_lim(2));
    lo = min(max(lon(pick), G.lon_lim(1)), G.lon_lim(2));
    % Same result as geointerp(Z, R, la, lo, "linear") to single-precision
    % rounding (rarely 1 ulp, about 1e-5 m, apart): the interpolant is built
    % once per tile, and for 3DEP the intrinsic coordinates use the same
    % arithmetic as geographicToIntrinsic at a tenth of its cost.
    [x, y] = intrinsic(G, la, lo);
    z(pick) = F(y, x);
end
end

function [F, G] = tile_or_fetch_again(file, source, tile_lat, tile_lon, sidecar_dir, options)
% Read a tile; if this tool's cached copy can't be read (a partial download
% or copy whose header reads but whose data is cut off), delete it and its
% decoded cache, fetch it again once, and read it again. A bad tile in
% another tool's cache (itu_p2001, earlier defaults) isn't deleted: the
% error names it.
try
    [F, G] = tile_cache(file, sidecar_dir, options.cache_gb);
    return
catch ME
    first = ME;
end
own = startsWith(string(file), string(fullfile(options.terrain_dir, source)) + filesep);
[~, base, ext] = fileparts(file);
side = string(fullfile(sidecar_dir, base + ext)) + [".zcache", ".rcache.mat"];
if ~own
    error('itm:terrain:BadTile', ['Terrain tile %s, in another tool''s cache, can''t be read: %s ' ...
        'Delete it (and %s, %s if they exist) and run again.'], file, first.message, side(1), side(2));
end
warning('itm:terrain:RefetchTile', 'Terrain tile %s can''t be read (%s); deleting it and fetching it again.', ...
    file, first.message);
delete_quietly(file);
delete_quietly(side(1));
delete_quietly(side(2));
tiff_meta(file, true);                       % forget what was read from the old file
file = itm_get_tile(source, tile_lat, tile_lon, char(options.terrain_dir), options.download, true);
try
    [F, G] = tile_cache(file, sidecar_dir, options.cache_gb);
catch ME
    error('itm:terrain:BadTile', 'Terrain tile %s can''t be read even after fetching it again: %s', ...
        file, ME.message);
end
end

function [z, ok] = sample_internal_tiles(file, lat, lon, sidecar_dir, cache_gb)
% Elevations from only the internal tiles of the GeoTIFF that the points
% use. ok is false (the caller reads the whole tile, as before) when the
% tile is already in memory, the file isn't stored in tiles, or the points
% need over 30 percent of its internal tiles.
%
% Bit-identical to the whole-tile read: the internal tiles get the same
% missing-value rules, points are grouped by the internal tiles their 2-by-2
% cells fall in, and each group is evaluated with the same interpolant on
% that block of the grid, with the query shifted by whole cells (exact in
% double). A block that touches the tile's outer edge keeps that edge, so
% the half-pixel 'nearest' border picks the same cell.
% Built-ins: Tiff.readEncodedTile (one internal tile, 3.6 ms against 199 ms
% for readgeoraster of a whole 3DEP tile), georasterinfo (geometry and
% missing-value code without reading the data), griddedInterpolant.
z = [];
ok = false;
F = tile_cache(file, sidecar_dir, cache_gb, true);
if ~isempty(F)
    return
end
M = tiff_meta(file);
if isempty(M)
    return
end
G = M.G;
la = min(max(lat, G.lat_lim(1)), G.lat_lim(2));
lo = min(max(lon, G.lon_lim(1)), G.lon_lim(2));
[x, y] = intrinsic(G, la, lo);
nr = M.sz(1);
nc = M.sz(2);
T = M.tile;                                    % internal tile size (square)
r0 = min(max(floor(y), 1), nr - 1);            % each point uses rows r0, r0 + 1
c0 = min(max(floor(x), 1), nc - 1);            % and columns c0, c0 + 1
g = [floor((r0 - 1) / T), floor(r0 / T), floor((c0 - 1) / T), floor(c0 / T)];   % zero-based tile rows, columns
[gu, ~, gi] = unique(g, 'rows');
need = unique([gu(:, 1), gu(:, 3); gu(:, 2), gu(:, 3); gu(:, 1), gu(:, 4); gu(:, 2), gu(:, 4)], 'rows');
if size(need, 1) > 0.3 * M.n_down * M.n_across
    return
end
w = warning('off', 'all');                     % libtiff notes on GeoTIFF tags
restore = onCleanup(@() warning(w));
try
    tf = Tiff(char(file), 'r');
catch
    return
end
closer = onCleanup(@() close(tf));
blocks = cell(M.n_down, M.n_across);
for k = 1:size(need, 1)
    i = need(k, 1);
    j = need(k, 2);
    try
        A = readEncodedTile(tf, i * M.n_across + j + 1);     % tiles are numbered across, then down
    catch
        return                                 % unreadable: the whole-tile read refetches it
    end
    h = min(T, nr - i * T);
    v = min(T, nc - j * T);
    A = single(A(1:h, 1:v));
    if ~isempty(M.missing)
        A = standardizeMissing(A, single(M.missing));
    end
    A(A < -1000) = NaN;                        % guard against unflagged fill values, as read_tile does
    blocks{i + 1, j + 1} = A;
end
zz = nan(size(x));
for q = 1:size(gu, 1)
    rows = gu(q, 1):gu(q, 2);
    cols = gu(q, 3):gu(q, 4);
    S = cell2mat(blocks(rows + 1, cols + 1));
    m = gi == q;
    Fq = griddedInterpolant(S, 'linear', 'nearest');
    zz(m) = Fq(y(m) - rows(1) * T, x(m) - cols(1) * T);
end
z = zz;
ok = true;
end

function M = tiff_meta(file, forget)
% Geometry, size, missing-value code, and internal tiling of a GeoTIFF,
% remembered for the session. Empty (and not remembered) when the file
% can't be read or isn't stored in square tiles of one band.
persistent memo
if isempty(memo)
    memo = containers.Map('KeyType', 'char', 'ValueType', 'any');
end
key = char(file);
if nargin >= 2 && forget
    if isKey(memo, key)
        remove(memo, key);
    end
    M = [];
    return
end
if isKey(memo, key)
    M = memo(key);
    return
end
M = [];
w = warning('off', 'all');
restore = onCleanup(@() warning(w));
try
    info = georasterinfo(key);
    tf = Tiff(key, 'r');
    closer = onCleanup(@() close(tf));
    if ~isTiled(tf) || getTag(tf, 'SamplesPerPixel') ~= 1 || ...
            getTag(tf, 'TileLength') ~= getTag(tf, 'TileWidth')
        return
    end
    T = getTag(tf, 'TileLength');
    sz = info.RasterSize;
    M = struct('G', geometry(info.RasterReference), 'sz', sz, 'tile', T, ...
        'n_down', ceil(sz(1) / T), 'n_across', ceil(sz(2) / T), 'missing', info.MissingDataIndicator);
    memo(key) = M;
catch
    M = [];
end
end

function [F, G] = tile_cache(file, sidecar_dir, cache_gb, peek)
% Least-recently-used in-memory cache of tile interpolants, capped by size.
% Decoding a GeoTIFF (LZW) takes about 170 ms; the decoded grid is also
% kept on disk in this tool's cache (<tile>.zcache and <tile>.rcache.mat),
% even for tiles shared from the itu_p2001 cache, and a new MATLAB or app
% process reads it in about 10 ms.
persistent names interps refs stamps bytes
if isempty(names)
    names = strings(0, 1); interps = {}; refs = {}; stamps = zeros(0, 1); bytes = zeros(0, 1);
end
hit = find(names == file, 1);
if ~isempty(hit)
    stamps(hit) = now_counter();
    F = interps{hit};
    G = refs{hit};
    return
end
if nargin >= 4 && peek          % only report what is in memory
    F = [];
    G = [];
    return
end
[~, base, ext] = fileparts(file);
[Z, R] = read_tile(file, fullfile(sidecar_dir, base + ext));
% 'nearest' extrapolation matches geointerp in the half-pixel border of a
% cells raster; points are clamped to the raster limits before lookup.
F = griddedInterpolant(Z, 'linear', 'nearest');
G = geometry(R);
names(end + 1, 1) = file;
interps{end + 1, 1} = F;
refs{end + 1, 1} = G;
stamps(end + 1, 1) = now_counter();
bytes(end + 1, 1) = 4 * numel(Z);
while sum(bytes) > cache_gb * 1e9 && numel(names) > 1     % keep the newest
    [~, old] = min(stamps);
    names(old) = []; interps(old) = []; refs(old) = []; stamps(old) = []; bytes(old) = [];
end
end

function [Z, R] = read_tile(file, sidecar_base)
zfile = string(sidecar_base) + ".zcache";
rfile = string(sidecar_base) + ".rcache.mat";
if isfile(zfile) && isfile(rfile)
    [ok, Z, R] = read_sidecars(zfile, rfile);
    if ~ok
        % On a network folder another process may be replacing the files
        % right now, so a good copy can fail to open for a moment: wait
        % and look once more before treating it as corrupt.
        pause(0.5);
        [ok, Z, R] = read_sidecars(zfile, rfile);
    end
    if ok
        return
    end
    % Corrupt or partial cache: remove it so it is rewritten from the
    % GeoTIFF below (best effort; another process may have removed it).
    delete_quietly(zfile);
    delete_quietly(rfile);
end
[Z, R] = readgeoraster(file, 'OutputType', 'single');
info = georasterinfo(file);
if ~isempty(info.MissingDataIndicator)
    Z = standardizeMissing(Z, single(info.MissingDataIndicator));
end
Z(Z < -1000) = NaN;            % guard against unflagged fill values
write_sidecars(Z, R, zfile, rfile);
end

function [ok, Z, R] = read_sidecars(zfile, rfile)
ok = false;
Z = [];
R = [];
try
    s = load(rfile, 'R', 'sz');
    % Check the byte count first: fread pads a short last column with
    % zeros, so a truncated file would otherwise pass a size check.
    d = dir(zfile);
    if isscalar(d) && d.bytes == 4 * prod(s.sz)
        fid = fopen(zfile, 'r');
        if fid >= 0
            Z = fread(fid, [s.sz(1) s.sz(2)], '*single');
            fclose(fid);
            ok = isequal(size(Z), s.sz);
            R = s.R;
        end
    end
catch
    ok = false;
end
end

function write_sidecars(Z, R, zfile, rfile)
% Best effort: a read-only cache folder just means decoding every time.
folder = fileparts(zfile);
if ~isfolder(folder)
    mkdir(folder);
end
% The grid file is written first and the small .mat last, and each is
% renamed into place atomically, so readers never see a partial pair.
try
    if ~isfile(zfile)
        [~, token] = fileparts(tempname);
        tmp = zfile + "." + token + ".part";
        fid = fopen(tmp, 'w');
        if fid < 0
            return
        end
        fwrite(fid, Z, 'single');
        fclose(fid);
        itm_publish_file(tmp, zfile);
    end
    itm_atomic_save(rfile, struct('R', R, 'sz', size(Z)));
catch
end
end

function G = geometry(R)
% Constants for intrinsic coordinates. For north-up cells rasters (USGS
% 3DEP), (lon - west) / extent + 0.5 matches geographicToIntrinsic bit for
% bit at a tenth of the cost. Postings rasters (Copernicus) use the
% built-in: it derives its latitude reference internally, and no direct
% formula tested matched it exactly (differences of 1e-11 in intrinsic y).
G.lat_lim = R.LatitudeLimits;
G.lon_lim = R.LongitudeLimits;
G.R = R;
G.fast = R.RasterInterpretation == "cells" && R.ColumnsStartFrom == "north" && ...
    R.RowsStartFrom == "west";
if G.fast
    G.dlat = R.CellExtentInLatitude;
    G.dlon = R.CellExtentInLongitude;
end
G.size = R.RasterSize;
end

function [x, y] = intrinsic(G, la, lo)
if G.fast
    x = (lo - G.lon_lim(1)) / G.dlon + 0.5;
    y = (G.lat_lim(2) - la) / G.dlat + 0.5;
else
    % At the raster limits the built-in can land a hair (~1e-12) outside
    % the outer postings, where the interpolant's 'nearest' extrapolation
    % would return a neighbor value instead of interpolating along the
    % edge. Clamp to the postings so edge points interpolate.
    [x, y] = geographicToIntrinsic(G.R, la, lo);
    x = min(max(x, 1), G.size(2));
    y = min(max(y, 1), G.size(1));
end
end

function delete_quietly(f)
% Another process can delete the file between isfile and delete; delete
% then warns (it doesn't error), so that warning is turned off here.
w = warning('off', 'MATLAB:DELETE:FileNotFound');
restore = onCleanup(@() warning(w));
try
    if isfile(f)
        delete(f);
    end
catch
end
clear restore
end

function c = now_counter()
persistent n
if isempty(n), n = 0; end
n = n + 1;
c = n;
end
