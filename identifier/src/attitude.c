#include "attitude.h"
#include "catalog_db.h"
#include <math.h>

/**
 * Builds a right-handed orthonormal frame from two non-collinear vectors.
 */
static bool make_frame(Vec3f primary_vector, Vec3f secondary_vector, Mat3f *frame) {
    Vec3f frame_x_axis = normalize3(primary_vector);
    Vec3f frame_y_axis = normalize3(cross3(primary_vector, secondary_vector));
    if (dot3(frame_y_axis, frame_y_axis) < 1e-6f) {
        return false;
    }
    Vec3f frame_z_axis = cross3(frame_x_axis, frame_y_axis);
    frame->m[0][0] = frame_x_axis.x; frame->m[0][1] = frame_y_axis.x; frame->m[0][2] = frame_z_axis.x;
    frame->m[1][0] = frame_x_axis.y; frame->m[1][1] = frame_y_axis.y; frame->m[1][2] = frame_z_axis.y;
    frame->m[2][0] = frame_x_axis.z; frame->m[2][1] = frame_y_axis.z; frame->m[2][2] = frame_z_axis.z;
    return true;
}

/**
 * Multiplies matrix a by transpose(matrix b), used by TRIAD frame alignment.
 */
static Mat3f mul_transpose_right(const Mat3f *left_matrix, const Mat3f *right_matrix) {
    Mat3f product = {{{0}}};
    for (uint8_t row_index = 0; row_index < 3; ++row_index) {
        for (uint8_t column_index = 0; column_index < 3; ++column_index) {
            for (uint8_t axis_index = 0; axis_index < 3; ++axis_index) {
                product.m[row_index][column_index] +=
                    left_matrix->m[row_index][axis_index] * right_matrix->m[column_index][axis_index];
            }
        }
    }
    return product;
}

/**
 * Estimates catalog-to-observed attitude using the TRIAD method.
 */
bool solve_attitude_triad(
    const uint16_t *hr_ids,
    const uint8_t *obs_ids,
    uint8_t count,
    const ObservedStar *observed_stars,
    Mat3f *rotation
) {
    if (count < 2) {
        return false;
    }

    Vec3f catalog_a;
    Vec3f catalog_b;
    if (!catalog_vector(hr_ids[0], &catalog_a) || !catalog_vector(hr_ids[1], &catalog_b)) {
        return false;
    }

    Vec3f observed_primary_vector = {
        observed_stars[obs_ids[0]].x,
        observed_stars[obs_ids[0]].y,
        observed_stars[obs_ids[0]].z,
    };
    Vec3f observed_secondary_vector = {
        observed_stars[obs_ids[1]].x,
        observed_stars[obs_ids[1]].y,
        observed_stars[obs_ids[1]].z,
    };
    Mat3f catalog_frame;
    Mat3f observed_frame;
    if (!make_frame(catalog_a, catalog_b, &catalog_frame) ||
        !make_frame(observed_primary_vector, observed_secondary_vector, &observed_frame)) {
        return false;
    }

    *rotation = mul_transpose_right(&observed_frame, &catalog_frame);
    return true;
}

/**
 * Writes inverse(matrix) transposed, which for a 3x3 is the cofactor matrix
 * divided by the determinant (since inverse = adjugate/det and adjugate =
 * cofactor transposed). Returns false when the matrix is numerically singular.
 */
static bool inverse_transpose(const Mat3f *matrix, Mat3f *result) {
    const float (*m)[3] = matrix->m;
    float cofactor[3][3];
    cofactor[0][0] =  (m[1][1] * m[2][2] - m[1][2] * m[2][1]);
    cofactor[0][1] = -(m[1][0] * m[2][2] - m[1][2] * m[2][0]);
    cofactor[0][2] =  (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
    cofactor[1][0] = -(m[0][1] * m[2][2] - m[0][2] * m[2][1]);
    cofactor[1][1] =  (m[0][0] * m[2][2] - m[0][2] * m[2][0]);
    cofactor[1][2] = -(m[0][0] * m[2][1] - m[0][1] * m[2][0]);
    cofactor[2][0] =  (m[0][1] * m[1][2] - m[0][2] * m[1][1]);
    cofactor[2][1] = -(m[0][0] * m[1][2] - m[0][2] * m[1][0]);
    cofactor[2][2] =  (m[0][0] * m[1][1] - m[0][1] * m[1][0]);

    float determinant = m[0][0] * cofactor[0][0] + m[0][1] * cofactor[0][1] + m[0][2] * cofactor[0][2];
    if (fabsf(determinant) < 1e-12f) {
        return false;
    }
    for (uint8_t row_index = 0; row_index < 3; ++row_index) {
        for (uint8_t column_index = 0; column_index < 3; ++column_index) {
            result->m[row_index][column_index] = cofactor[row_index][column_index] / determinant;
        }
    }
    return true;
}

/**
 * Returns the determinant of a 3x3 matrix.
 */
static float determinant3(const Mat3f *matrix) {
    const float (*m)[3] = matrix->m;
    return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
           m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
           m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

/**
 * Estimates catalog-to-observed attitude by least squares over all matches.
 *
 * Wahba's problem asks for the rotation maximizing sum(observed_i . R * catalog_i).
 * Its solution is the orthogonal factor of the polar decomposition of the attitude
 * profile matrix B = sum(observed_i * catalog_i^T): if observed_i = R0 * catalog_i
 * exactly then B = R0 * sum(catalog_i * catalog_i^T), a rotation times a symmetric
 * positive-definite matrix, whose orthogonal factor is R0.
 *
 * The orthogonal factor is reached with Higham's iteration R <- (R + R^-T)/2, which
 * converges quadratically and needs only a 3x3 inverse — no SVD or eigensolver. The
 * seed is already near a rotation (it comes from a verified attitude), so a handful
 * of iterations suffice.
 */
bool refine_attitude_wahba(
    const uint16_t *hr_ids,
    const uint8_t *obs_ids,
    uint8_t count,
    const ObservedStar *observed_stars,
    Mat3f *rotation
) {
    /* Two correspondences are what TRIAD already uses; refining needs a third to
       have any least-squares information to add. */
    if (count < 3) {
        return false;
    }

    Mat3f profile = {{{0}}};
    uint8_t used_count = 0;
    for (uint8_t match_index = 0; match_index < count; ++match_index) {
        Vec3f catalog_direction;
        if (!catalog_vector(hr_ids[match_index], &catalog_direction)) {
            continue;
        }
        const ObservedStar *observed = &observed_stars[obs_ids[match_index]];
        float observed_axis[3] = { observed->x, observed->y, observed->z };
        float catalog_axis[3] = { catalog_direction.x, catalog_direction.y, catalog_direction.z };
        for (uint8_t row_index = 0; row_index < 3; ++row_index) {
            for (uint8_t column_index = 0; column_index < 3; ++column_index) {
                profile.m[row_index][column_index] += observed_axis[row_index] * catalog_axis[column_index];
            }
        }
        ++used_count;
    }
    if (used_count < 3) {
        return false;
    }

    Mat3f estimate = profile;
    for (uint8_t iteration = 0; iteration < 16; ++iteration) {
        Mat3f estimate_inverse_transpose;
        if (!inverse_transpose(&estimate, &estimate_inverse_transpose)) {
            return false;
        }
        float total_change = 0.0f;
        for (uint8_t row_index = 0; row_index < 3; ++row_index) {
            for (uint8_t column_index = 0; column_index < 3; ++column_index) {
                float averaged = 0.5f * (estimate.m[row_index][column_index] +
                                         estimate_inverse_transpose.m[row_index][column_index]);
                total_change += fabsf(averaged - estimate.m[row_index][column_index]);
                estimate.m[row_index][column_index] = averaged;
            }
        }
        if (total_change < 1e-7f) {
            break;
        }
    }

    /* A determinant of -1 means the correspondences resolved to a mirror, which is
       not a physical attitude; reject rather than hand back a reflection. */
    float estimate_determinant = determinant3(&estimate);
    if (estimate_determinant < 0.99f || estimate_determinant > 1.01f) {
        return false;
    }

    *rotation = estimate;
    return true;
}
