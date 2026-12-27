// Independent model of the detector: direct box means, set-based opening, flood fill.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

struct RefStar { long x64, y64, sx, sy; long area, bright; };
struct RefResult { std::vector<RefStar> stars; int components = 0, labels = 0; };   // labels: provisional labels the hardware needs (it has 1023)

inline RefResult reference(const std::vector<uint8_t> &g, int w, int h, int thr, bool morph, int amin, int amax) {
    auto mean = [&](int x, int y, int r) {
        long s = 0, n = 0;
        for (int j = std::max(0, y - r); j <= std::min(h - 1, y + r); ++j)
            for (int i = std::max(0, x - r); i <= std::min(w - 1, x + r); ++i) { s += g[j * w + i]; ++n; }
        return s / n;
    };
    std::vector<uint8_t> m(w * h), t(w * h);
    for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) m[y * w + x] = mean(x, y, 1) - mean(x, y, 5) >= thr;
    if (morph) for (int pass = 0; pass < 2; ++pass) {
        for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) {
            bool all = true, any = false;
            for (int j = std::max(0, y - 1); j <= std::min(h - 1, y + 1); ++j)
                for (int i = std::max(0, x - 1); i <= std::min(w - 1, x + 1); ++i) { all &= m[j * w + i]; any |= m[j * w + i]; }
            t[y * w + x] = pass ? any : all;
        }
        m = t;
    }
    RefResult r;
    for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) if (m[y * w + x])
        r.labels += !((x && m[y * w + x - 1]) || (y && x && m[(y - 1) * w + x - 1]) || (y && m[(y - 1) * w + x]) ||
                      (y && x + 1 < w && m[(y - 1) * w + x + 1]));
    std::vector<int> stack;
    for (int p = 0; p < w * h; ++p) if (m[p]) {
        RefStar s{};
        stack.push_back(p); m[p] = 0;
        while (!stack.empty()) {
            int q = stack.back(), x = q % w, y = q / w;
            stack.pop_back();
            s.area++; s.sx += x; s.sy += y; s.bright += g[q];
            for (int j = std::max(0, y - 1); j <= std::min(h - 1, y + 1); ++j)
                for (int i = std::max(0, x - 1); i <= std::min(w - 1, x + 1); ++i)
                    if (m[j * w + i]) { m[j * w + i] = 0; stack.push_back(j * w + i); }
        }
        if (s.area < amin || s.area > amax || !s.bright) continue;
        s.x64 = s.sx * 64 / s.area; s.y64 = s.sy * 64 / s.area;
        r.components++; r.stars.push_back(s);
    }
    std::stable_sort(r.stars.begin(), r.stars.end(), [](const RefStar &a, const RefStar &b) { return a.bright > b.bright; });
    if (r.stars.size() > 20) r.stars.resize(20);
    return r;
}
