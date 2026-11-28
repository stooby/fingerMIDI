//
//  AudioEngine.h
//  fingerMIDI
//
//  Created by Scott Tooby on 5/23/26.
//

#ifndef AudioEngine_h
#define AudioEngine_h

#ifdef __OBJC__
#import <Foundation/Foundation.h>

@interface AudioEngine : NSObject

/// Starts audio file playback. The AVAudioEngine and RNBO DSP continue running
/// regardless — this only gates whether PCM data is fed to RNBO.
- (void)start;

/// Stops audio file playback. The AVAudioEngine and RNBO DSP keep running so
/// that effects tails (delay, reverb, etc.) ring out naturally.
- (void)stop;

/// Stops the AVAudioEngine hardware IO in preparation for an offline render.
/// Call on the main thread before renderOfflineAudio(to:includeTail:) or renderOfflineMIDI().
/// Always pair with a subsequent call to resumeAfterOfflineRender().
- (void)stopForOfflineRender NS_SWIFT_NAME(stopForOfflineRender());

/// Restores the AVAudioEngine hardware IO and re-prepares RNBO for real-time
/// processing after an offline render. Call on the main thread, then call
/// pushAllValuesToEngine() via ParameterStore to restore parameter state.
- (void)resumeAfterOfflineRender NS_SWIFT_NAME(resumeAfterOfflineRender());

- (void)setParameterWithIndex:(int)index value:(float)value NS_SWIFT_NAME(setParameter(index:value:));
- (void)setParameterWithId:(NSString *)parameterId value:(float)value NS_SWIFT_NAME(setParameter(id:value:));
- (int)numParameters;
- (NSDictionary<NSString *, id> *)parameterInfoAtIndex:(int)index NS_SWIFT_NAME(parameterInfo(at:));
/// Loads `url` into the host PCM buffers, replacing any loaded file. Returns NO (leaving the
/// previously loaded audio untouched) if the file can't be opened, read, or converted.
- (BOOL)loadAudioFileFromURL:(NSURL *)url;
- (void)rewindToStart;
- (void)setPlayheadPosition:(int64_t)frame;

// MARK: Live input recording (Step 9 — Workflow 2b, no monitoring)

/// Begins recording live audio input (mic / interface) to `url` as an unprocessed
/// file (Branch A): installs a tap on the engine's input node that writes each
/// incoming buffer to disk. Forces the file transport to its stopped/silent state
/// so RNBO is fed silence (no monitoring; effects tails ring out). Request
/// microphone permission before calling. No-op if already recording.
- (void)startRecordingToURL:(NSURL *)url NS_SWIFT_NAME(startRecording(to:));

/// Stops recording, removes the input tap, finalizes the file on disk, and returns
/// its URL (nil if not recording or on failure). Load the returned file via
/// -loadAudioFileFromURL: to hand off to the file-playback pipeline (Workflow 2b → 1a/1b).
- (nullable NSURL *)stopRecording NS_SWIFT_NAME(stopRecording());

/// YES while a live-input recording is in progress. Atomic — safe from the main thread.
@property (readonly) BOOL isRecording;

/// Elapsed time in milliseconds since the current recording started (0 when not
/// recording). Drives the MM:SS.MMM position display.
@property (readonly) double recordingElapsedMs;

/// Snapshot of the live recording waveform as min/max Float32 pairs
/// [min₀, max₀, min₁, max₁, ...] over the current 60-second scrolling window — same
/// flat layout as -waveformThumbnailDataWithBinCount:. Bins past the live playhead
/// read as (0, 0); the view draws only up to the playhead. Safe from the main thread.
@property (readonly, nullable) NSData *recordingWaveformBins;

/// Downsamples the left-channel PCM into `binCount` min/max pairs, returned
/// as a flat NSData of Float32 values: [min₀, max₀, min₁, max₁, ...].
/// Returns nil if no audio is loaded. O(N) in total PCM frame count.
/// Call on a background thread immediately after loadAudioFileFromURL:.
- (nullable NSData *)waveformThumbnailDataWithBinCount:(NSInteger)binCount
    NS_SWIFT_NAME(waveformThumbnailData(binCount:));

/// Current playhead position as a fraction in [0, 1] of total file length.
/// Atomic load — safe to read from the main thread at 30 fps.
@property (readonly) double playheadFraction;

/// Total loaded PCM frame count. Returns 0 if no audio is loaded.
@property (readonly) int64_t totalFrameCount;

/// Hardware sample rate in Hz. Used by the Swift layer to convert frame counts to milliseconds.
@property (readonly) double sampleRate;

/// The RNBO patch's onset-detection / processing latency in milliseconds — the delay between an
/// audio onset and RNBO emitting its MIDI event. Single source of truth (currently a hardcoded
/// placeholder; a future update will feed it from the patch's `processingLatency` outport). Used by
/// the overlay to left-shift MIDI blocks into alignment with the waveform, and internally to size
/// the post-seek MIDI settling window.
@property (readonly) double processingLatencyMs;

/// Returns all MIDI events accumulated since the last call (or since the last reset) and clears
/// the buffer. Each element is an NSDictionary with keys:
///   "timestampMs" → NSNumber (double) — RNBO engine time in milliseconds
///   "bytes"       → NSData           — raw MIDI bytes (1–3 bytes per event)
- (NSArray<NSDictionary<NSString *, id> *> *)collectAndClearMidiEvents
    NS_SWIFT_NAME(collectAndClearMidiEvents());

/// Call on the main thread immediately before start() (and after setPlayheadPosition()
/// when seeking during playback) to start a fresh real-time capture timeline. Discards
/// any events still buffered from the previous session so stale events aren't drawn
/// against the new timeline. Timestamps are stamped per-block on the audio thread, so
/// no cross-thread anchor is set here.
- (void)beginRealTimeCapture NS_SWIFT_NAME(beginRealTimeCapture());

/// Returns all MIDI events accumulated during real-time playback since the last call.
/// Timestamps are already file-relative milliseconds — converted on the audio thread
/// when each event was produced. Same dictionary format as
/// collectAndClearMidiEvents(). Safe to call from the main thread.
- (NSArray<NSDictionary<NSString *, id> *> *)collectAndClearRealTimeMidiEvents
    NS_SWIFT_NAME(collectAndClearRealTimeMidiEvents());

/// Returns all spectral outport messages (SpectralCentroid / SpectralFlatness)
/// captured during real-time playback since the last call, and clears the buffer.
/// Drained from a lock-free ring the audio thread fills; boxing happens here on the
/// main thread. Each element is an NSDictionary with keys:
///   "feature" → NSNumber (int)    — 0 = SpectralCentroid, 1 = SpectralFlatness
///   "value"   → NSNumber (double) — the measured spectral value
/// Delivery is suppressed during offline renders, so this only reflects live playback.
/// Safe to call from the main thread.
- (NSArray<NSDictionary<NSString *, id> *> *)collectAndClearSpectralEvents
    NS_SWIFT_NAME(collectAndClearSpectralEvents());

/// Offline audio export. Runs the full loaded PCM array through RNBO in a tight loop (no audio
/// device) and writes the processed output to an audio file at `url`. Blocking — call from a
/// background thread. Call stopForOfflineRender() on the main thread before dispatching.
/// When `includeTail` is YES, rendering continues past the end of the source (feeding silence)
/// until the effects tail decays below -96 dBFS, then fades to an exact 0.0 final sample
/// (capped at 60 s). When NO, the output length equals the source length.
/// Returns YES on success, NO on failure (error written to `outError`).
- (BOOL)renderOfflineAudioToURL:(NSURL *)url
                    includeTail:(BOOL)includeTail
                          error:(NSError **)outError
    NS_SWIFT_NAME(renderOfflineAudio(to:includeTail:));

/// Offline MIDI export. Runs the full loaded PCM array through RNBO in a tight loop (no audio
/// device), accumulating all MIDI events emitted by the patch. Blocking — call from a background
/// thread. Call stopForOfflineRender() on the main thread before dispatching.
/// After this returns, retrieve the accumulated events via -collectAndClearMidiEvents.
- (void)renderOfflineMIDI NS_SWIFT_NAME(renderOfflineMIDI());

/// Callback invoked on the main thread whenever the RNBO patch internally writes a
/// new value to a watched parameter (currently SpecFlatCutoff and SpecCentCutoff,
/// which the patch sets after EnableTraining runs). Self-writes from
/// -setParameterWithIndex:value: / -setParameterWithId:value: are filtered out at
/// the source-id level and never reach this block. `index` is the RNBO parameter
/// index; `value` is the new value.
@property (nonatomic, copy, nullable) void (^parameterChangeHandler)(int index, float value);

/// Invoked on the main thread when an audio I/O configuration change (e.g. the user
/// switches the default input/output device) forces an in-progress recording to be
/// finalized early. The engine hands back the partial recording's URL (nil on failure)
/// so the UI can leave recording mode and load whatever was captured.
@property (nonatomic, copy, nullable) void (^recordingInterruptedHandler)(NSURL * _Nullable url);
@end
#endif

#endif /* AudioEngine_h */
