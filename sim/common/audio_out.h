// ============================================================================
// Mirage 64 — the lab bench's loudspeaker (sim/common/audio_out.h)
// ============================================================================
// The sound chip makes 48,000 samples per SIMULATED second. The lab bench
// simulates slower than real time (~40%), so per REAL second only ~19,000
// arrive. Played as they come, everything would sound like a tape running
// slow: 1.5 octaves too low. So this speaker does one of three things:
//
//   keeping up   (the simulation runs at real speed): the samples go straight out
//   stretching   (slower): the sound is cut into short overlapping pieces
//                (21 ms) that are spread out over real time. Each piece is
//                played at its true speed, so NOTES KEEP THEIR PITCH; the music
//                just plays slower, as slow as the simulation runs. Each next
//                piece is picked where it lines up best with the last one
//                (WSOLA: "waveform similarity overlap-add"), so joins don't click.
//   recording    the exact samples are kept; "Play recording" plays them
//                afterwards at true speed: exactly what the FPGA will send to HDMI.
//
// The speaker only ever hears the audio pins' samples: the simulation stays
// exactly the hardware.
// ============================================================================
#pragma once

#include <chrono>
#include <cstdint>
#include <string>
#include <vector>

class AudioOut {
public:
    static constexpr int kRate = 48000;

    AudioOut() = default;
    ~AudioOut();
    AudioOut(const AudioOut&) = delete;
    AudioOut& operator=(const AudioOut&) = delete;

    // Open the PC's audio output (SDL must be initialized with SDL_INIT_AUDIO).
    bool Open(std::string* error);
    bool IsOpen() const { return dev_ != 0; }

    // Samples from the audio pins, as they come out of the simulation.
    void Feed(const std::vector<int16_t>& samples);
    // Once per frame of the GUI: keep the PC's audio output supplied.
    void Update();

    // Settings
    bool enabled = true;          // the speaker on/off (the hardware runs either way)
    float volume = 0.8f;

    // What it's doing (for the panel)
    double Speed() const { return speed_; }          // simulated seconds per real second
    bool Stretching() const { return mode_ == Mode::Stretch; }
    bool PlayingRecording() const { return play_pos_ >= 0; }
    // The most recent samples from the hardware (oldest first), for an oscilloscope.
    std::vector<int16_t> Recent(size_t n) const;

    // Recording the exact samples
    void StartRecording() { record_.clear(); recording_ = true; }
    void StopRecording() { recording_ = false; }
    bool Recording() const { return recording_; }
    const std::vector<int16_t>& Recorded() const { return record_; }
    void PlayRecording();         // true speed; the live sound pauses meanwhile
    void StopPlaying() { play_pos_ = -1; }

private:
    enum class Mode { Direct, Stretch };
    void Queue(const float* s, size_t n);
    void Stretch(size_t want);
    void ResetStretch();

    uint32_t dev_ = 0;
    Mode mode_ = Mode::Direct;

    // Measuring the simulation's speed: samples arriving per real second
    using Clock = std::chrono::steady_clock;
    Clock::time_point t_last_ = Clock::now(), t_fed_ = Clock::now();
    double speed_ = 1.0;
    size_t fed_since_ = 0;

    // Input waiting to be played (floats, -1..1)
    std::vector<float> in_;
    double in_pos_ = 0;           // stretch: where the next piece should start (in in_)
    size_t natural_ = 0;          // stretch: where the last piece would have continued
    std::vector<float> tail_;     // stretch: the second half of the last piece (overlap-add)
    bool primed_ = false;

    std::vector<int16_t> recent_; // ring of recent samples for the scope
    size_t recent_at_ = 0;

    bool recording_ = false;
    std::vector<int16_t> record_;
    long play_pos_ = -1;
};
