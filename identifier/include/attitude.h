#ifndef ATTITUDE_H
#define ATTITUDE_H

#include <stdbool.h>
#include "star_math.h"
#include "star_types.h"

/**
 * Solves catalog-to-observed attitude from the first two non-collinear matches.
 */
bool solve_attitude_triad(
    const uint16_t *hr_ids,
    const uint8_t *obs_ids,
    uint8_t count,
    const ObservedStar *observed_stars,
    Mat3f *rotation
);

/**
 * Refines attitude over every supplied correspondence by solving Wahba's problem.
 *
 * TRIAD uses only the first two matches, so its attitude error is set by two
 * centroids no matter how many stars were verified. This least-squares solution
 * uses all `count` of them, shrinking angular error by roughly sqrt(count/2).
 *
 * On failure *rotation is left untouched, so the caller keeps its TRIAD estimate.
 */
bool refine_attitude_wahba(
    const uint16_t *hr_ids,
    const uint8_t *obs_ids,
    uint8_t count,
    const ObservedStar *observed_stars,
    Mat3f *rotation
);

#endif
