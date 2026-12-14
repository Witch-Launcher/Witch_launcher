#pragma once

#import <Foundation/Foundation.h>

// Periodic phys_footprint sampler for Jetsam diagnosis.
// Started once when the game JVM launches; logs one line per interval so the
// footprint curve (native + GPU/IOKit, invisible to JVM heap stats) can be
// correlated with game log events (world join, chunk builds, etc.).
// Logging switch for the sampler (memory-measurement logging).
// Must be called before WitchMemSamplerStart. When NO, the [MemSample] log
// lines and MobileGL dumps are silenced, but the timer still runs and the
// 75%/90% thresholds still fire (cache trim/GC + the RAM-full warning
// dialog), because those protect the session rather than diagnose it.
void WitchMemSamplerSetEnabled(BOOL enabled);
void WitchMemSamplerStart(void);

// Stop the periodic sampler without crashing. Safe to call repeatedly; the
// next WitchMemSamplerStart (a new game session) recreates the timer.
void WitchMemSamplerStop(void);

// Immediate one-shot sample with a tag (e.g. world-join markers).
void WitchMemSampleMark(const char *tag);

// Stop the periodic sampler during crash/abort paths: malloc_zone_statistics
// and NSLog re-enter JVM signal handlers (JVM_handle_bsd_signal ->
// VMError::report_and_die) and fight over the malloc zone lock, which is how
// a single native fault turns into stack-guard recursion across threads.
void WitchMemSamplerNoteCrash(void);
