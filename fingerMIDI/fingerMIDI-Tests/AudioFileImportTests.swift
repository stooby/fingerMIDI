//
//  AudioFileImportTests.swift
//  fingerMIDI-Tests
//
//  Tests for AudioEngine.loadAudioFile(from:), the single entry point behind the Import
//  button, drag-and-drop onto the waveform, and record-stop (ContentView.loadFile).
//
//  The contract under test: the method returns true and swaps in the new audio (resetting
//  the playhead) on success; on any failure it returns false and leaves the previously
//  loaded audio and playhead untouched. ContentView.loadFile relies on that to skip its
//  UI reset and show the "Couldn't Open Audio File" alert.
//
//  Invalid inputs are generated into a per-run temp directory; the one valid file that is
//  checked in (TestFiles/iPhone13_WindowSill.wav) is the "already loaded" audio.
//

import AVFoundation
import XCTest
@testable import fingerMIDI

final class AudioFileImportTests: XCTestCase {

    // MARK: Per-test state

    private var engine: AudioEngine!
    private var tempDir: URL!

    /// Base name of the checked-in valid audio file in `fingerMIDI-Tests/TestFiles/`.
    private let fixtureName = "iPhone13_WindowSill"

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Constructing the store constructs the AudioEngine and starts AVAudioEngine, as at
        // app launch. Only the engine is used here.
        engine = ParameterStore().engine

        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fingerMIDI-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Halt the render callback so no live audio graph outlives the test (same reasoning
        // as MIDITranscriptionTests.tearDownWithError).
        engine?.stopForOfflineRender()
        engine = nil
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: Successful loads

    func testLoadValidFileSucceeds() throws {
        let url = try fixtureURL(ext: "wav")

        XCTAssertTrue(engine.loadAudioFile(from: url))
        XCTAssertGreaterThan(engine.totalFrameCount, 0)
        XCTAssertEqual(engine.playheadFraction, 0)
    }

    func testLoadConvertsMonoAtDifferentSampleRateToEngineRate() throws {
        // 0.5 s of mono audio at 22.05 kHz exercises the converter path (upmix + resample).
        let url = try writeWAV(named: "tone.wav", seconds: 0.5, sampleRate: 22_050, channels: 1)

        XCTAssertTrue(engine.loadAudioFile(from: url))

        let expectedFrames = 0.5 * engine.sampleRate
        XCTAssertEqual(Double(engine.totalFrameCount), expectedFrames,
                       accuracy: expectedFrames * 0.02 + 64,
                       "Loaded length should be ~0.5 s at the engine rate (\(engine.sampleRate) Hz)")
    }

    func testSuccessfulLoadReplacesPreviousAudioAndResetsPlayhead() throws {
        let first = try fixtureURL(ext: "wav")
        let second = try writeWAV(named: "short.wav", seconds: 0.5, sampleRate: 44_100, channels: 2)

        XCTAssertTrue(engine.loadAudioFile(from: first))
        let firstFrames = engine.totalFrameCount
        engine.setPlayheadPosition(firstFrames / 2)
        XCTAssertGreaterThan(engine.playheadFraction, 0.4, "Precondition: playhead moved off zero")

        XCTAssertTrue(engine.loadAudioFile(from: second))

        XCTAssertLessThan(engine.totalFrameCount, firstFrames,
                          "The short file should have replaced the longer one")
        XCTAssertEqual(engine.playheadFraction, 0, "A new file starts at the beginning")
    }

    // MARK: Failed loads

    func testLoadEmptyFileFails() throws {
        let url = tempDir.appendingPathComponent("empty.wav")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))

        XCTAssertFalse(engine.loadAudioFile(from: url))
        XCTAssertEqual(engine.totalFrameCount, 0)
    }

    func testLoadNonAudioDataWithAudioExtensionFails() throws {
        let url = tempDir.appendingPathComponent("garbage.wav")
        try Data("not audio".utf8).write(to: url)

        XCTAssertFalse(engine.loadAudioFile(from: url))
        XCTAssertEqual(engine.totalFrameCount, 0)
    }

    func testLoadMissingFileFails() {
        let url = tempDir.appendingPathComponent("does-not-exist.wav")

        XCTAssertFalse(engine.loadAudioFile(from: url))
        XCTAssertEqual(engine.totalFrameCount, 0)
    }

    func testLoadValidHeaderWithZeroFramesFails() throws {
        // A well-formed WAV with no audio data, which AVAudioFile opens but reports length 0.
        let url = try writeWAV(named: "zero-frames.wav", seconds: 0, sampleRate: 44_100, channels: 2)

        XCTAssertFalse(engine.loadAudioFile(from: url))
        XCTAssertEqual(engine.totalFrameCount, 0)
    }

    func testFailedLoadLeavesPreviousAudioAndPlayheadUntouched() throws {
        let valid = try fixtureURL(ext: "wav")
        let garbage = tempDir.appendingPathComponent("garbage.wav")
        try Data("not audio".utf8).write(to: garbage)

        XCTAssertTrue(engine.loadAudioFile(from: valid))
        let frames = engine.totalFrameCount
        engine.setPlayheadPosition(frames / 2)
        let playhead = engine.playheadFraction
        XCTAssertGreaterThan(playhead, 0.4, "Precondition: playhead moved off zero")

        XCTAssertFalse(engine.loadAudioFile(from: garbage))

        XCTAssertEqual(engine.totalFrameCount, frames, "Failed import must not unload the old audio")
        XCTAssertEqual(engine.playheadFraction, playhead, "Failed import must not reset the playhead")
    }

    func testEngineStillLoadsValidFileAfterFailedLoad() throws {
        let garbage = tempDir.appendingPathComponent("garbage.wav")
        try Data("not audio".utf8).write(to: garbage)
        let valid = try fixtureURL(ext: "wav")

        XCTAssertFalse(engine.loadAudioFile(from: garbage))
        XCTAssertTrue(engine.loadAudioFile(from: valid))
        XCTAssertGreaterThan(engine.totalFrameCount, 0)
    }

    // MARK: Helpers

    /// Writes a 16-bit PCM WAV of `seconds` of a 440 Hz tone into the temp directory.
    /// `seconds == 0` writes a valid header with no audio frames.
    private func writeWAV(named name: String, seconds: Double,
                          sampleRate: Double, channels: AVAudioChannelCount) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        // Scoped so the AVAudioFile is released (and the header finalized) before it is read.
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let frames = AVAudioFrameCount(seconds * sampleRate)
            if frames > 0 {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                            frameCapacity: frames))
                buffer.frameLength = frames
                let data = try XCTUnwrap(buffer.floatChannelData)
                for channel in 0..<Int(channels) {
                    for i in 0..<Int(frames) {
                        data[channel][i] = 0.5 * Float(sin(2 * Double.pi * 440 * Double(i) / sampleRate))
                    }
                }
                try file.write(from: buffer)
            }
        }
        return url
    }

    /// Locates the checked-in valid test file (same lookup as MIDITranscriptionTests).
    private func fixtureURL(ext: String) throws -> URL {
        let bundle = Bundle(for: Self.self)
        if let bundled = bundle.url(forResource: fixtureName, withExtension: ext)
            ?? bundle.url(forResource: fixtureName, withExtension: ext, subdirectory: "TestFiles") {
            return bundled
        }
        // .../fingerMIDI-Tests/AudioFileImportTests.swift → .../fingerMIDI-Tests/TestFiles/
        let onDisk = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TestFiles/\(fixtureName).\(ext)")
        guard FileManager.default.isReadableFile(atPath: onDisk.path) else {
            throw XCTSkip("""
                Test file \(fixtureName).\(ext) is unavailable: it is not in the test bundle's \
                resources, and \(onDisk.path) is not readable from the sandboxed test host. \
                It should be picked up automatically from fingerMIDI-Tests/TestFiles/.
                """)
        }
        return onDisk
    }
}
