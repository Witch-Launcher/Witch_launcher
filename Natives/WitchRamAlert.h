#pragma once

#import <Foundation/Foundation.h>

// In-game "RAM almost full" warning dialog. Shown by the memory sampler when
// the process footprint crosses its 75% (warning) / 90% (critical) share of
// the Jetsam allowance, so the player can save the world and exit before the
// system kills the game. "Got it" only dismisses the dialog — quitting/saving
// is left to the player. Ticking "Don't show again" on the dialog (or the
// matching switch in Settings) sets warnings.ram_never_warn and silences the
// dialog until the player turns that switch back off in Settings.
//
// Safe to call from any thread: presentation is marshalled to the main queue.
void WitchRamAlertShow(uint64_t footprintBytes, uint64_t limitBytes,
                       double usedPct, BOOL critical);

// Clear the on-screen flag when a game session ends (the window/root VC is
// swapped back to the launcher, which drops the alert without running its
// action handler).
void WitchRamAlertReset(void);
