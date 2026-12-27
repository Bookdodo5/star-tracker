// Renders a catalog star field with a known attitude. Used by --selftest on the board and by the simulation.
#pragma once
#include <cstdint>
#include <random>
#include <vector>

struct SkyTruth {
    double ra_deg, dec_deg, roll_deg;
    double boresight[3];
    int stars;                  // catalog stars down to magnitude 6.5 in the picture
};

// The pointing and the noise come from `rng`, so a seed always gives the same picture.
std::vector<uint8_t> render_sky(std::mt19937 &rng, int width, int height, double fov_deg, SkyTruth &truth);

double separation_deg(double ra1, double dec1, double ra2, double dec2);
