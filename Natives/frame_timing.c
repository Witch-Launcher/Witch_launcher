#include "frame_timing.h"

#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define TM_FRAME_HISTORY_CAP 32768
#define TM_FRAME_MAX_GAP 2.0

typedef struct {
    double t;
    unsigned char generated;
} tm_frame_entry_t;

static tm_frame_entry_t tmFrames[TM_FRAME_HISTORY_CAP];
static size_t tmFrameHead;
static size_t tmFrameCount;
static double tmLastFrameTime;
static pthread_mutex_t tmFrameLock = PTHREAD_MUTEX_INITIALIZER;
static _Thread_local int tmNextFrameGenerated;

static double tmNowSeconds(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0.0;
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

void tm_frame_timing_note_frame(void) {
    int generated = tmNextFrameGenerated ? 1 : 0;
    tmNextFrameGenerated = 0;

    double now = tmNowSeconds();
    if (now <= 0.0) return;

    pthread_mutex_lock(&tmFrameLock);
    if (tmLastFrameTime > 0.0) {
        double dt = now - tmLastFrameTime;
        if (dt > 0.0 && dt <= TM_FRAME_MAX_GAP) {
            tmFrames[tmFrameHead].t = now;
            tmFrames[tmFrameHead].generated = (unsigned char)generated;
            tmFrameHead = (tmFrameHead + 1) % TM_FRAME_HISTORY_CAP;
            if (tmFrameCount < TM_FRAME_HISTORY_CAP) tmFrameCount++;
        } else if (dt > TM_FRAME_MAX_GAP) {
            tmFrameCount = 0;
            tmFrameHead = 0;
        }
    }
    tmLastFrameTime = now;
    pthread_mutex_unlock(&tmFrameLock);
}

void tm_frame_timing_mark_generated(void) {
    tmNextFrameGenerated = 1;
}

void tm_frame_timing_clear_generated(void) {
    tmNextFrameGenerated = 0;
}

void tm_frame_timing_reset(void) {
    pthread_mutex_lock(&tmFrameLock);
    tmFrameHead = 0;
    tmFrameCount = 0;
    tmLastFrameTime = 0.0;
    pthread_mutex_unlock(&tmFrameLock);
    tmNextFrameGenerated = 0;
}

static int tmCompareDouble(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
}

int tm_frame_timing_snapshot(double windowSeconds, int includeGenerated,
                             tm_frame_stats_t *out) {
    if (!out) return -1;
    memset(out, 0, sizeof(*out));

    if (windowSeconds < 1.0) windowSeconds = 1.0;
    if (windowSeconds > 300.0) windowSeconds = 300.0;
    includeGenerated = includeGenerated ? 1 : 0;

    double now = tmNowSeconds();
    if (now <= 0.0) return -1;

    tm_frame_entry_t *entries = NULL;
    size_t count = 0;
    double lastFrameTime = 0.0;

    pthread_mutex_lock(&tmFrameLock);
    count = tmFrameCount;
    lastFrameTime = tmLastFrameTime;
    if (count > 0) {
        entries = malloc(count * sizeof(*entries));
        if (entries) {
            size_t oldest = (tmFrameHead + TM_FRAME_HISTORY_CAP - count) % TM_FRAME_HISTORY_CAP;
            for (size_t i = 0; i < count; i++) {
                entries[i] = tmFrames[(oldest + i) % TM_FRAME_HISTORY_CAP];
            }
        }
    }
    pthread_mutex_unlock(&tmFrameLock);

    if (!entries || count < 2 || lastFrameTime <= 0.0 ||
        now - lastFrameTime > TM_FRAME_MAX_GAP) {
        free(entries);
        return -1;
    }

    double *intervals = malloc(count * sizeof(*intervals));
    if (!intervals) {
        free(entries);
        return -1;
    }

    double start = now - windowSeconds;
    double previousAny = 0.0;
    double previousReal = 0.0;
    int haveAny = 0;
    int haveReal = 0;
    size_t n = 0;

    for (size_t i = 0; i < count; i++) {
        tm_frame_entry_t entry = entries[i];
        if (includeGenerated) {
            if (haveAny && entry.t >= start) {
                double dt = entry.t - previousAny;
                if (dt > 0.0 && dt <= TM_FRAME_MAX_GAP) {
                    intervals[n++] = dt;
                    out->last_frame_ms = dt * 1000.0;
                }
            }
            previousAny = entry.t;
            haveAny = 1;
        } else if (!entry.generated) {
            if (haveReal && entry.t >= start) {
                double dt = entry.t - previousReal;
                if (dt > 0.0 && dt <= TM_FRAME_MAX_GAP) {
                    intervals[n++] = dt;
                    out->last_frame_ms = dt * 1000.0;
                }
            }
            previousReal = entry.t;
            haveReal = 1;
        }
    }

    free(entries);
    if (n == 0) {
        free(intervals);
        return -1;
    }

    double sum = 0.0;
    for (size_t i = 0; i < n; i++) sum += intervals[i];
    if (sum <= 0.0) {
        free(intervals);
        return -1;
    }

    qsort(intervals, n, sizeof(*intervals), tmCompareDouble);

    out->fps = (double)n / sum;
    out->frame_time_ms = sum * 1000.0 / (double)n;
    out->min_frame_ms = intervals[0] * 1000.0;
    out->max_frame_ms = intervals[n - 1] * 1000.0;
    out->sample_count = (unsigned int)n;

    size_t worst1 = (size_t)ceil((double)n * 0.01);
    if (worst1 < 1) worst1 = 1;
    if (worst1 > n) worst1 = n;
    size_t worst01 = (size_t)ceil((double)n * 0.001);
    if (worst01 < 1) worst01 = 1;
    if (worst01 > n) worst01 = n;

    double sum1 = 0.0;
    for (size_t i = n - worst1; i < n; i++) sum1 += intervals[i];
    double sum01 = 0.0;
    for (size_t i = n - worst01; i < n; i++) sum01 += intervals[i];

    out->low1_avg_fps = 1.0 / (sum1 / (double)worst1);
    out->low01_avg_fps = 1.0 / (sum01 / (double)worst01);
    out->low1_percentile_fps = 1.0 / intervals[n - worst1];
    out->low01_percentile_fps = 1.0 / intervals[n - worst01];

    free(intervals);
    return 0;
}
