classdef test_tile_window_rev1 < matlab.unittest.TestCase
    %TEST_TILE_WINDOW_REV1 Reading only the part of a decoded tile that a
    %   call needs gives the same elevations, bit for bit, as loading the
    %   whole tile. Uses one real 3DEP tile (USGS_1_n39w077, lat 38 to 39,
    %   lon -77 to -76), downloaded if it isn't cached.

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
            % A terrain folder holding the GeoTIFF and its decoded copy
            [~, info] = itm_terrain_elevation_rev1(38.5, -76.5, source="usgs3dep");
            src = info.tiles(endsWith(info.tiles, 'USGS_1_n39w077.tif'));
            tc.assumeNotEmpty(src, 'Tile not available');
            f = tc.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            tc.dir_ = fullfile(f.Folder, 'terrain');
            mkdir(fullfile(tc.dir_, 'usgs3dep'));
            copyfile(src(1), fullfile(tc.dir_, 'usgs3dep'));
            clear functions %#ok<CLFUNC>
            itm_terrain_elevation_rev1(38.5, -76.5, terrain_dir=tc.dir_, download=false, window=false);   % writes the decoded copy
            clear functions %#ok<CLFUNC>
        end
    end

    methods (Test)
        function paths_match_full_tile(tc)
            % A diagonal, a north-south, and an east-west path, 2000 points each
            t = linspace(0, 1, 2000)';
            la = [38.02 + 0.95*t; 38.01 + 0.98*t; 38.4321 + 0*t];
            lo = [-76.98 + 0.9*t; -76.3333 + 0*t; -76.99 + 0.98*t];
            [zw, iw] = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false);
            tc.verifyGreaterThanOrEqual(iw.n_window, 1, 'the windowed read was not used');
            clear functions %#ok<CLFUNC>
            [zf, jf] = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false, window=false);
            tc.verifyEqual(jf.n_window, 0);
            tc.verifyTrue(isequaln(zw, zf), 'windowed elevations differ from the full tile');
            tc.verifyEqual(iw.source_code, jf.source_code);
        end

        function edges_and_corners_match(tc)
            % On and just inside every edge and corner (half-pixel border,
            % where the interpolant extrapolates to the nearest cell)
            e = [0, 1e-9, 1e-5, 1/7200, 1/3600, 0.5];
            a = [38 + e, 39 - e(2:end)];
            o = [-77 + e, -76 - e(2:end)];
            [A, O] = ndgrid(a, o);
            keep = floor(A) == 38 & floor(O) == -77;          % points this tile owns
            la = A(keep); lo = O(keep);
            for k = 1:numel(la)                               % one point per call: a window each time
                clear functions %#ok<CLFUNC>
                [zw, iw] = itm_terrain_elevation_rev1(la(k), lo(k), terrain_dir=tc.dir_, download=false);
                clear functions %#ok<CLFUNC>
                zf = itm_terrain_elevation_rev1(la(k), lo(k), terrain_dir=tc.dir_, download=false, window=false);
                tc.verifyTrue(isequaln(zw, zf), sprintf('differs at %.10g, %.10g', la(k), lo(k)));
                tc.verifyEqual(iw.n_window, 1);
            end
        end

        function scattered_points_load_the_whole_tile(tc)
            % Points all over the tile need most of it: one full load, no windows
            rs = RandStream('mrg32k3a', 'Seed', 3);
            la = 38 + 0.999*rand(rs, 5000, 1); lo = -77 + 0.999*rand(rs, 5000, 1);
            [zw, iw] = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(iw.n_window, 0);
            % The tile is now in memory: a narrow path uses it, not the disk
            t = linspace(0, 1, 500)';
            [z2, i2] = itm_terrain_elevation_rev1(38.1 + 0.5*t, -76.9 + 0.1*t, terrain_dir=tc.dir_, download=false);
            tc.verifyEqual(i2.n_window, 0);
            clear functions %#ok<CLFUNC>
            tc.verifyTrue(isequaln(zw, itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false, window=false)));
            clear functions %#ok<CLFUNC>
            [z3, i3] = itm_terrain_elevation_rev1(38.1 + 0.5*t, -76.9 + 0.1*t, terrain_dir=tc.dir_, download=false);
            tc.verifyGreaterThanOrEqual(i3.n_window, 1);
            tc.verifyTrue(isequaln(z2, z3));
        end

        function cut_off_decoded_copy_is_rebuilt(tc)
            % A decoded copy cut in half: the windowed read must not use it
            t = linspace(0, 1, 500)';
            la = 38.1 + 0.8*t; lo = -76.9 + 0.8*t;
            z_ref = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false, window=false);
            zfile = fullfile(tc.dir_, 'usgs3dep', 'USGS_1_n39w077.tif.zcache');
            full_bytes = dir(zfile).bytes;
            fid = fopen(zfile, 'r'); b = fread(fid, floor(full_bytes/2), '*uint8'); fclose(fid);
            fid = fopen(zfile, 'w'); fwrite(fid, b); fclose(fid);
            clear functions %#ok<CLFUNC>
            z = itm_terrain_elevation_rev1(la, lo, terrain_dir=tc.dir_, download=false);
            tc.verifyTrue(isequaln(z, z_ref));
            tc.verifyEqual(dir(zfile).bytes, full_bytes, 'decoded copy not rebuilt');
        end
    end
end
