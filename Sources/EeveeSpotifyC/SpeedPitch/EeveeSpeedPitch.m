// The calls Swift makes (include/EeveeSpeedPitch.h). SpeedPitchEngine.m changes the sound and
// SpeedPitchClock.x keeps Spotify's progress bar in step with it.
//
// Adapted from the upstream file of the same name: the log goes to a sink the Swift side passes
// in, and to NSLog until it does. The engine only logs off the render thread, so this is never
// called from a realtime callback.
#import "EeveeSpeedPitch.h"
#import "SpeedPitchPrivate.h"
#include <math.h>

static BOOL sg_reachable, sg_clockHooked;
static BOOL sg_verbose;
static void (^sg_logSink)(NSString *message);

static void writeLine(NSString *message) {
    void (^sink)(NSString *) = sg_logSink;
    if (sink != nil) {
        sink(message);
        return;
    }
    NSLog(@"[EeveeSpotify][SpeedPitch] %@", message);
}

void EeveeSpeedPitchSetVerboseLogging(BOOL verbose) {
    sg_verbose = verbose;
}

void EeveeSpeedPitchLog(NSString *format, ...) {
    if (!sg_verbose) return;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    writeLine(message);
}

BOOL EeveeSpeedPitchInstall(BOOL pitchFollowsSpeed, void (^log)(NSString *message)) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_logSink = [log copy];
        BOOL canSpeed = NO;
        sg_reachable = SpeedPitchEngineInstall(pitchFollowsSpeed, &canSpeed);
        sg_clockHooked = SpeedPitchClockInstall();
        SPLog(@"installed: output %@, speed %@", sg_reachable ? @"reached" : @"not reached",
              canSpeed && sg_clockHooked ? @"possible once Spotify connects its output" : @"off");
    });
    return sg_reachable;
}

BOOL EeveeSpeedPitchSpeedAvailable(void) {
    return sg_clockHooked && SpeedPitchEngineTapped();
}

BOOL EeveeSpeedPitchPitchAvailable(void) {
    return sg_reachable || SpeedPitchEngineTapped();
}

double EeveeSpeedPitchSpeed(void) {
    return SpeedPitchEngineSpeed();
}

void EeveeSpeedPitchSetSpeed(double speed) {
    if (!isfinite(speed)) speed = 1.0;
    float next = (float)fmax(0.25, fmin(speed, 4));
    // A speed set while the engine has lost Spotify's output waits for it to come back; 1x can
    // always be put back.
    if (!EeveeSpeedPitchSpeedAvailable() && next != 1) return;
    SpeedPitchClockSpeedWillChange(SpeedPitchEngineSpeed(), next);
    SpeedPitchEngineSetSpeed(next);
}

float EeveeSpeedPitchSemitones(void) {
    return SpeedPitchEngineSemitones();
}

void EeveeSpeedPitchSetSemitones(float semitones) {
    if (!EeveeSpeedPitchPitchAvailable()) return;
    if (!isfinite(semitones)) semitones = 0.0f;
    SpeedPitchEngineSetSemitones(fmaxf(-24, fminf(semitones, 24)));
}

BOOL EeveeSpeedPitchPitchFollowsSpeed(void) {
    return SpeedPitchEngineFollows();
}

void EeveeSpeedPitchSetPitchFollowsSpeed(BOOL follows) {
    SpeedPitchEngineSetFollows(follows);
}

double EeveeSpeedPitchSecondsSinceAudioRendered(void) {
    return SpeedPitchEngineSecondsSincePlayed();
}
