# Star Tracker

Point a camera at the sky, get back where it's pointing (RA, DEC, roll).

A C++ centroid extractor finds the stars, a C implementation of TETRA identifies
them against a baked Tycho-2 catalog, and Python drives it through one DLL.
About 5 ms per frame, better than 0.02 degrees on real sky images.

`simulator/` is the other half: it renders a fake sky on a phone screen, lets the
tracker photograph it, and scores the answer against what it commanded.

## Setup

MinGW (GCC 13+), CMake 3.20+, Python 3.10+ with `numpy` and `opencv-python`
(`mss` too if you want to capture the screen).

```powershell
cmake -S live -B live/build-mingw -G "MinGW Makefiles" -DCMAKE_BUILD_TYPE=Release
cmake --build live/build-mingw
```

Or run `python gui.py` and click Build, which does the same thing.

## Running the tracker

```powershell
python gui.py                                                       # build + run live
python live_identify.py --source 0          --fov 12 --fov-search   # webcam
python live_identify.py --source video.avi  --fov 12 --morph 0      # video file
python live_identify.py --source frame.ppm  --fov 12                # still image
python live_identify.py --source screen     --fov 12 --show         # a monitor
python pi_identify.py --fov 12                                      # Pi + Sentech GigE
```

`live_identify.py` takes anything OpenCV opens, including an MJPEG URL.
`pi_identify.py` is the same solver on the Pi's camera, with a preview on :8080.

`--fov` is your guess at the horizontal field of view; `--fov-search` works out
the real one from the first solve. `--morph 0` keeps faint stars (real sky), `1`
is the default. Also `--scale`, `--show`, `--save out.avi`, `--monitor N`,
`--region x,y,w,h`, `--cam-width`, `--cam-height`, `--list-monitors`.

Pixels are assumed square, so pass the horizontal FOV and the vertical one falls
out of the image height. For a 7 x 4 camera pass `--fov 7` at native resolution.

The database was built for 12 x 9.5 degrees. Other fields still solve correctly
when they solve, just less often. `identifier/generated/db_meta.json` is the
source of truth for what was built.

## Running the simulator

```powershell
python -m simulator serve --fov 12
python -m simulator serve --fov 12 --tracker "python pi_identify.py --fov 12 --no-stream" --autostart
```

Phone opens `http://<host>:8090/` and becomes the sky. You open
`http://<host>:8090/control` to point it, tumble it, start the tracker and watch
the error. Or script it:

```powershell
python -m simulator control --host <host>:8090 point_at 83.8 -5.4
python -m simulator control --host <host>:8090 --status
```

No phone or camera needed to test the loop, just point the tracker at the
simulator's own stream:

```powershell
python -m simulator serve --fov 12 --tracker "python live_identify.py --source http://127.0.0.1:8090/stream --fov 12 --morph 0 --quiet" --autostart
```

Commands: `point_at`, `hold`, `slew`, `roll`, `gimbal_tumble`, `free_tumble`,
`lost_in_space`, `blank`, `flash`. `gimbal_tumble` drifts three Euler angles,
which is easy to command but not how anything moves; `free_tumble` integrates a
torque-free rigid body, so the spin nutates and the boresight loops.

```powershell
python -m simulator detumble          # closed loop: estimates -> controller -> kill the tumble
python -m simulator detumble --image  # through the full image pipeline
python -m simulator detumble --hil    # real time, real camera
python -m simulator selftest          # every module's self-check
```

The pipeline lags a few hundred ms, so truth is timestamped and matched to when
the photo was taken. The `/calibrate-delay` button measures it. Accuracy counts
only static `hold` windows by default.

## Running on an FPGA board

[fpga/](fpga/README.md) has the same pipeline for a Zynq board (ALINX AX7010 with
an MT9V034 camera): star detection and tetrad features in Verilog, identification
in C++ on the ARM cores, with a simulation that runs both together.

## Checking accuracy

```powershell
python benchmarks\batch_dss_compare.py --count 20 --fov-w 12 --fov-h 9.5 --tolerance 0.5
```

Pulls real sky images from SkyView and reports how many solved. `coverage_sweep.py`
and `sweep_db.py` tune database size against coverage.

Rebuild the database after changing the catalog filter or DB parameters:

```powershell
python identifier\tools\export_catalog_db.py
python identifier\tools\export_tetra_db.py
```

The second takes about 10 minutes.

## Layout

```
gui.py                    build + run live
live_identify.py          capture (OpenCV) -> DLL -> attitude
pi_identify.py            Sentech GigE camera on the Pi
data/tycho2.csv           the catalog everything is built from

live/                     libstar_live.dll: the in-process core
centroid/                 DoG, threshold, morphological open, connected components
identifier/src/           camera_model, identify_tetra, verify, attitude, catalog_db
identifier/generated/     baked C arrays + db_meta.json
identifier/tools/         database export scripts

simulator/renderer.py     Tycho-2 -> pinhole projection -> starfield
simulator/commands.py     point_at, slew, tumble
simulator/freebody.py     rigid-body physics + detumble controller
simulator/stream_server.py, web/    MJPEG stream, control API, phone page
simulator/dut.py          three ways to drive it: vectors, images, real optics

benchmarks/               accuracy runs, database tuning
media/                    test-image rendering, plots
src/star_tracker_core.py  host-side DB construction
```

## Notes

TETRA matches edge *ratios*, so the lookup is scale-free. That's why a bad FOV
guess still finds the right tetrad, and why the matched catalog angles then pin
the focal length with no sweep.

The camera model uses north up, east left, and negates both pixel axes for a
right-handed (east, north, boresight) frame. Get the handedness wrong and the
attitude comes out mirrored.

Attitude is solved twice: a cheap two-star TRIAD seed per candidate, then least
squares over every matched star. That refinement buys about 6x on roll and
almost nothing on boresight, which is sampling-limited. For better pointing, add
pixels, not field of view.
