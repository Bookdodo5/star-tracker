#include "sky.h"

#include <algorithm>
#include <cmath>

extern "C" {
#include "catalog_db.h"
}

static constexpr double PI = 3.14159265358979323846, DEG = 180.0 / PI;

std::vector<uint8_t> render_sky(std::mt19937 &rng, int width, int height, double fov_deg, SkyTruth &t) {
    auto uniform = [&] { return (rng() + 0.5) / 4294967296.0; };
    double ra = 2 * PI * uniform(), dec = std::asin(2 * uniform() - 1), roll = 2 * PI * uniform() - PI;
    double sa = std::sin(ra), ca = std::cos(ra), sd = std::sin(dec), cd = std::cos(dec), cr = std::cos(roll), sr = std::sin(roll);
    double east[3] = {-sa, ca, 0}, north[3] = {-sd * ca, -sd * sa, cd}, b[3] = {cd * ca, cd * sa, sd}, x[3], y[3];
    for (int i = 0; i < 3; ++i) { y[i] = cr * north[i] + sr * east[i]; x[i] = cr * east[i] - sr * north[i]; }
    t = {ra * DEG, dec * DEG, roll * DEG, {b[0], b[1], b[2]}, 0};

    std::vector<float> light((size_t)width * height, 12.0f);
    double focal = width * 0.5 / std::tan(fov_deg / DEG / 2);
    for (int i = 0; i < catalog_star_count; ++i) {
        const CatalogStar &c = catalog_stars[i];
        if (c.mag_q100 > 650) continue;
        double v[3] = {c.x / 32767.0, c.y / 32767.0, c.z / 32767.0}, d = 0, u = 0, w = 0;
        for (int k = 0; k < 3; ++k) { d += v[k] * b[k]; u += v[k] * x[k]; w += v[k] * y[k]; }
        if (d < 0.5) continue;
        double px = (width - 1) / 2.0 - u / d * focal, py = (height - 1) / 2.0 - w / d * focal;
        if (px < 1 || py < 1 || px > width - 2 || py > height - 2) continue;
        ++t.stars;
        double peak = 110 * std::pow(10, -0.4 * (c.mag_q100 / 100.0 - 6.5)), s = 1.1;
        for (int j = std::max(0, (int)py - 9); j < std::min(height, (int)py + 10); ++j)
            for (int k = std::max(0, (int)px - 9); k < std::min(width, (int)px + 10); ++k)
                light[(size_t)j * width + k] += (float)(peak * std::exp(-((k - px) * (k - px) + (j - py) * (j - py)) / (2 * s * s)));
    }
    std::vector<uint8_t> image(light.size());
    for (size_t i = 0; i < light.size(); ++i) {
        double noise = 2.0 * std::sqrt(-2 * std::log(uniform())) * std::cos(2 * PI * uniform());
        image[i] = (uint8_t)std::clamp(std::lround(light[i] + noise), 0L, 255L);
    }
    return image;
}

double separation_deg(double ra1, double dec1, double ra2, double dec2) {
    double d1 = dec1 / DEG, d2 = dec2 / DEG;
    double c = std::sin(d1) * std::sin(d2) + std::cos(d1) * std::cos(d2) * std::cos((ra1 - ra2) / DEG);
    return std::acos(std::clamp(c, -1.0, 1.0)) * DEG;
}
