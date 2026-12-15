classdef test_tiff_tiles_rev1 < matlab.unittest.TestCase
    %TEST_TIFF_TILES_REV1 Reading only the GeoTIFF's internal tiles that a
    %   call needs gives the same elevations, bit for bit, as loading the
    %   whole tile. Uses one real 3DEP tile (USGS_1_n39w077: lat 38 to 39,
    %   lon -77 to -76; 3612-by-3612 cells in 512-by-512 internal tiles),
    %   downloaded if it isn't cached.

    properties
        dir_
    end

    methods (TestClassSetup)
        function add_path(~)
            addpath(fileparts(fileparts(mfilename('fullpath'))));
        end
    end

    methods (TestMethodSetup)
        function fresh_folder(tc)
            % A terrain folder holding only the GeoTIFF (no decoded copy)
            [~, info] = itm_terrain_elevation_rev1(38.5, -76.5, source="usgs3dep");
            src = info.tiles(endsWith(info.tiles, 'USGS_1_n39w077.tif'));
            tc.assumeNotEmpty(src, 'Tile not available');
            f = tc.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            tc.dir_ = fullfile(f.Folder, 'terrain');
            mkdir(fullfile(tc.dir_, 'usgs3dep'));
            copyfile(src(1), fullfile(tc.dir_, 'usgs3dep'));
            clear functions %#ok<CLFUNC>
        end
    end

    methods (Test)
        function paths_match_whole_tile(tc)
            % A diagonal, a north-south, and an east-west path, 2000 points
            % each, one call per path. Internal tiles touched (8 by 8 grid):
            % diagonal about 15, the others 8 each, all under the 30 percent
            % limit (19.2 of 64), so each call reads internal tiles. All
            % three in one call would touch about 27 and read the whole tile.
            t = linspace(0, 1, 2000)';
            P = {38.02 + 0.95*t, -76.98 + 0.9*t; 38.01 + 0.98*t, -76.3333 + 0*t; 38.4321 + 0*t, -76.99 + 0.98*t};
            for p = 1:size(P, 1)
                clear functions %#ok<CLFUNC>
                [zw, iw] = itm_terrain_elevation_rev1(P{p, 1}, P{p, 2}, terrain_dir=tc.dir_, download=false);
                tc.verifyEqual(iw.n_window, 1, sprintf('path %d: internal tiles were not used', p));
                clear functions %#ok<CLFUNC>
                [zf, jf] = itm_terrain_elevation_rev1(P{p, 1}, P{p, 2}, terrain_dir=tc.dir_, download=false, window=false);
                tc.verifyEqual(jf.n_window, 0);
                tc.verifyTrue(isequaln(zw, zf), sprintf('path %d: elevations differ from the whole tile', p));
                tc.verifyEqual(iw.source_code, jf.source_code);
            end
            % All three at once: over the limit, so a whole read
            clear functions %#ok<CLFUNC>
            [~, ia] = itm_terrain_elevation_rev1(vertcat(P{:, 1}), vertcat(P{:, 2}), terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(ia.n_window, 0);
        end

        function internal_tile_borders_match(tc)
            % Points on and around the 512-cell internal tile borders, where
            % the interpolation uses cells from two or four internal tiles.
            % Cell k (1-based) is centered at 38 + 1/7200 ... ; border
            % between cells 512 and 513 is at x = 512.5 in cell units.
            cell_deg = 1 / 3612;                      % approximate; points only need to be near borders
            k = [511.5, 512, 512.25, 512.5, 512.75, 513, 1024.5, 3071.9, 3584.5];
            off = (k - 0.5) * cell_deg;
            [A, O] = ndgrid(39 - off, -77 + off);
            la = A(:); lo = O(:);
            [zw, iw] = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(iw.n_window, 1);
            clear functions %#ok<CLFUNC>
            zf = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false, window=false);
            tc.verifyTrue(isequaln(zw, zf));
        end

        function edges_and_corners_match(tc)
            % On and just inside every outer edge and corner (the half-pixel
            % border, where the interpolant extrapolates to the nearest cell),
            % including the partial last internal tile row and column
            e = [0, 1e-9, 1e-5, 1/7200, 1/3600, 0.5];
            a = [38 + e, 39 - e(2:end)];
            o = [-77 + e, -76 - e(2:end)];
            [A, O] = ndgrid(a, o);
            keep = floor(A) == 38 & floor(O) == -77;
            la = A(keep); lo = O(keep);
            for k = 1:numel(la)
                clear functions %#ok<CLFUNC>
                [zw, iw] = itm_terrain_elevation_rev1(la(k), lo(k), terrain_dir=tc.dir_, download=false);
                clear functions %#ok<CLFUNC>
                zf = itm_terrain_elevation_rev1(la(k), lo(k), terrain_dir=tc.dir_, download=false, window=false);
                tc.verifyTrue(isequaln(zw, zf), sprintf('differs at %.10g, %.10g', la(k), lo(k)));
                tc.verifyEqual(iw.n_window, 1);
            end
        end

        function scattered_points_load_the_whole_tile(tc)
            % Points all over the tile need most internal tiles: one whole
            % load, kept in memory, and later calls use the copy in memory
            rs = RandStream('mrg32k3a', 'Seed', 3);
            la = 38 + 0.999*rand(rs, 5000, 1); lo = -77 + 0.999*rand(rs, 5000, 1);
            [zw, iw] = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(iw.n_window, 0);
            t = linspace(0, 1, 500)';
            [~, i2] = itm_terrain_elevation_rev1(38.1 + 0.5*t, -76.9 + 0.1*t, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(i2.n_window, 0);
            clear functions %#ok<CLFUNC>
            tc.verifyTrue(isequaln(zw, itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false, window=false)));
        end

        function windowed_read_writes_no_files(tc)
            % Internal tiles are read from the GeoTIFF: no decoded copy written
            t = linspace(0, 1, 500)';
            itm_terrain_elevation_rev1(38.1 + 0.8*t, -76.9 + 0.8*t, terrain_dir=tc.dir_, download=false);
            d = dir(fullfile(tc.dir_, 'usgs3dep'));
            tc.verifyEqual(sort(string({d(~[d.isdir]).name})), "USGS_1_n39w077.tif");
        end

        function back_to_back_calls(tc)
            % Two windowed calls on different parts of the tile: the second
            % must not reuse cells from the first
            t = linspace(0, 1, 800)';
            [z1, i1] = itm_terrain_elevation_rev1(38.05 + 0.1*t, -76.95 + 0.9*t, terrain_dir=tc.dir_, download=false);
            [z2, i2] = itm_terrain_elevation_rev1(38.9 - 0.8*t, -76.5 + 0.02*t, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual([i1.n_window, i2.n_window], [1, 1]);
            clear functions %#ok<CLFUNC>
            tc.verifyTrue(isequaln(z1, itm_terrain_elevation_rev1(38.05 + 0.1*t, -76.95 + 0.9*t, terrain_dir=tc.dir_, download=false, window=false)));
            clear functions %#ok<CLFUNC>
            tc.verifyTrue(isequaln(z2, itm_terrain_elevation_rev1(38.9 - 0.8*t, -76.5 + 0.02*t, terrain_dir=tc.dir_, download=false, window=false)));
        end
    end
end
