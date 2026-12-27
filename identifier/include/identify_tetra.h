#ifndef IDENTIFY_TETRA_H
#define IDENTIFY_TETRA_H

#include <stdbool.h>
#include "star_types.h"

/**
 * Identifies one field using only the TETRA database and catalog verification.
 */
bool identify_tetra(const ObservedStar *observed_stars, uint8_t observed_star_count, MatchResult *result);

/**
 * One tetrad with a precomputed TETRA feature: the five shortest of its six edges divided by
 * the longest, ascending, scaled to 65535. obs_ids index the observed star array.
 */
typedef struct {
    uint8_t obs_ids[4];
    uint16_t feature[5];
} TetraSeed;

/**
 * Identifies one field from a short list of tetrads computed by the FPGA (fpga/rtl/st_embed.v).
 *
 * Same lookup, verification and refinement as identify_tetra, but it only looks at the given
 * tetrads. On false the caller can still run identify_tetra on the same stars.
 */
bool identify_tetra_seeded(
    const ObservedStar *observed_stars,
    uint8_t observed_star_count,
    const TetraSeed *seeds,
    uint8_t seed_count,
    MatchResult *result
);

/**
 * Identifies one field when the seed FOV may be far from the true FOV.
 *
 * The TETRA feature lookup is scale-invariant (edge ratios), so it finds the right
 * tetrad at any FOV. This routine uses a matched tetrad's true catalog angles to
 * recover the focal-length scale, rescales the whole observed set, and re-runs the
 * normal identifier. On success, result->focal_scale = f_true / f_seed so the caller
 * can lock the recovered FOV. Bootstrap-only (more expensive than identify_tetra);
 * later frames should reuse the locked FOV with identify_tetra.
 */
bool identify_tetra_calibrate(const ObservedStar *observed_stars, uint8_t observed_star_count, MatchResult *result);

#endif
