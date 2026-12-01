#ifndef FRAME_TIMING_H
#define FRAME_TIMING_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    double fps;                  // time-weighted FPS over the window
    double frame_time_ms;        // average frame time over the window
    double last_frame_ms;        // last interval in the window
    double min_frame_ms;
    double max_frame_ms;
    double low1_avg_fps;         // (sum of slowest 1% frame times) -> FPS
    double low01_avg_fps;        // (sum of slowest 0.1% frame times) -> FPS
    double low1_percentile_fps;  // 99th percentile frame time -> FPS
    double low01_percentile_fps; // 99.9th percentile frame time -> FPS
    unsigned int sample_count;
} tm_frame_stats_t;

// Called once per presented frame. Reads and clears the per-thread
// "generated frame" marker set by tm_frame_timing_mark_generated().
void tm_frame_timing_note_frame(void);

// Frame-generation bridges call these around vkQueuePresentKHR() for an
// interpolated frame, on the same thread that invokes the present callback.
void tm_frame_timing_mark_generated(void);
void tm_frame_timing_clear_generated(void);

void tm_frame_timing_reset(void);

// Builds stats from frames inside window_seconds. When include_generated is 0,
// interpolated frames are ignored and intervals are measured between real
// frames only. Returns 0 on success, -1 when there is no usable history.
int tm_frame_timing_snapshot(double window_seconds, int include_generated,
                             tm_frame_stats_t *out);

#ifdef __cplusplus
}
#endif

#endif
