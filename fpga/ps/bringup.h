// Board bring-up checks. They print what they find and return true when everything is fine.
#pragma once
#include <string>

#include "star_tracker.h"

// PL without a camera: sends rendered star fields through the detector and compares the attitude with the truth.
bool run_selftest(StarTracker &tracker, RegIo &io, float fov_deg);
// Camera wiring: I2C, pixel clock, frame size, then every data line on its own. Call after start_camera().
bool run_camtest(StarTracker &tracker, RegIo &io);
// Saves a picture as PGM. Takes height / 4 frames.
void save_snapshot(StarTracker &tracker, const std::string &path);
// One sharpness reading from four rows in the middle of the picture; larger is sharper.
void print_focus(StarTracker &tracker);
