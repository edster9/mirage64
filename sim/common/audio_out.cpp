// ============================================================================
// Mirage 64 — the lab bench's loudspeaker (sim/common/audio_out.cpp)
// ============================================================================
#include "audio_out.h"

#include <SDL.h>

#include <algorithm>
#include <cmath>

namespace {
constexpr size_t kFrame = 1024;         // one piece: 21 ms
constexpr size_t kHop = kFrame / 2;     // pieces overlap by half (their Hann windows add up to 1)
constexpr size_t kSearch = 256;         // how far to look for the best-fitting piece (+-5 ms)
constexpr size_t kTarget = 3072;        // keep ~64 ms queued at the PC's audio output
constexpr double kQuietSeconds = 0.15;  // nothing new for this long: the hardware is paused

float Window(size_t i) {                // Hann: 0 at the ends, 1 in the middle
    static std::vector<float> w = [] {
        std::vector<float> v(kFrame);
        const double pi = 3.14159265358979323846;
        for (size_t k = 0; k < kFrame; ++k) v[k] = float(0.5 - 0.5 * std::cos(2.0 * pi * double(k) / double(kFrame)));
        return v;
    }();
    return w[i];
}
}  // namespace

AudioOut::~AudioOut() {
    if (dev_) SDL_CloseAudioDevice(dev_);
}

bool AudioOut::Open(std::string* error) {
    SDL_AudioSpec want{}, have{};
    want.freq = kRate;
    want.format = AUDIO_S16SYS;
    want.channels = 1;
    want.samples = 1024;
    dev_ = SDL_OpenAudioDevice(nullptr, 0, &want, &have, 0);
    if (!dev_) {
        if (error) *error = SDL_GetError();
        return false;
    }
    SDL_PauseAudioDevice(dev_, 0);
    recent_.assign(4096, 0);
    return true;
}

void AudioOut::Feed(const std::vector<int16_t>& samples) {
    if (samples.empty()) return;
    fed_since_ += samples.size();
    t_fed_ = Clock::now();
    if (recording_) record_.insert(record_.end(), samples.begin(), samples.end());
    if (!recent_.empty()) {
        for (int16_t s : samples) {
            recent_[recent_at_] = s;
            recent_at_ = (recent_at_ + 1) % recent_.size();
        }
    }
    if (!dev_ || !enabled || PlayingRecording()) return;
    for (int16_t s : samples) in_.push_back(float(s) / 32768.0f);
}

std::vector<int16_t> AudioOut::Recent(size_t n) const {
    std::vector<int16_t> out;
    if (recent_.empty()) return out;
    n = std::min(n, recent_.size());
    for (size_t i = 0; i < n; ++i) out.push_back(recent_[(recent_at_ + recent_.size() - n + i) % recent_.size()]);
    return out;
}

void AudioOut::PlayRecording() {
    if (record_.empty() || !dev_) return;
    SDL_ClearQueuedAudio(dev_);
    play_pos_ = 0;
    in_.clear();
    ResetStretch();
}

void AudioOut::Queue(const float* s, size_t n) {
    std::vector<int16_t> out(n);
    for (size_t i = 0; i < n; ++i) out[i] = int16_t(std::clamp(s[i] * volume, -1.0f, 1.0f) * 32767.0f);
    SDL_QueueAudio(dev_, out.data(), uint32_t(n * sizeof(int16_t)));
}

void AudioOut::ResetStretch() {
    primed_ = false;
    tail_.assign(kHop, 0.0f);
}

void AudioOut::Update() {
    // How fast is the simulation? Samples per real second / 48,000, smoothed.
    const auto now = Clock::now();
    const double dt = std::chrono::duration<double>(now - t_last_).count();
    if (dt >= 0.25) {
        const double inst = double(fed_since_) / (dt * kRate);
        speed_ = std::clamp(0.6 * speed_ + 0.4 * inst, 0.0, 1.5);
        fed_since_ = 0;
        t_last_ = now;
    }
    if (!dev_) return;

    const size_t queued = SDL_GetQueuedAudioSize(dev_) / sizeof(int16_t);
    if (queued >= kTarget) return;
    const size_t want = kTarget - queued;

    if (PlayingRecording()) {                                 // the recording, at true speed
        const size_t n = std::min(want, record_.size() - size_t(play_pos_));
        std::vector<float> buf(n);
        for (size_t i = 0; i < n; ++i) buf[i] = float(record_[size_t(play_pos_) + i]) / 32768.0f;
        Queue(buf.data(), n);
        play_pos_ += long(n);
        if (size_t(play_pos_) >= record_.size()) play_pos_ = -1;
        return;
    }
    if (!enabled) {
        in_.clear();
        return;
    }
    // Paused (nothing new for a while): let the speaker fall silent.
    if (std::chrono::duration<double>(now - t_fed_).count() > kQuietSeconds) {
        if (mode_ == Mode::Stretch) {
            in_.clear();
            ResetStretch();
        }
        if (in_.empty()) return;
    }

    // Keeping up, or stretching? (A little hysteresis so it doesn't flip back and forth.)
    const Mode m = speed_ > 0.97 ? Mode::Direct : speed_ < 0.93 ? Mode::Stretch : mode_;
    if (m != mode_) {
        mode_ = m;
        ResetStretch();
    }
    if (mode_ == Mode::Direct) {
        if (in_.size() > size_t(kRate) * 3 / 10)              // fallen behind: skip ahead (keep 0.1 s)
            in_.erase(in_.begin(), in_.end() - kRate / 10);
        const size_t n = std::min(want, in_.size());
        Queue(in_.data(), n);
        in_.erase(in_.begin(), in_.begin() + long(n));
    } else {
        Stretch(want);
    }
}

// WSOLA: each output hop (512 samples) is the overlap-add of the last piece's
// second half and a new piece's first half. The new piece is taken near where
// the input "should" be by now (in_pos_, which moves on more slowly than the
// output: the stretch), at the spot whose start looks most like how the last
// piece would have continued (natural_), so the two blend without a click.
void AudioOut::Stretch(size_t want) {
    if (!primed_) {
        if (in_.size() < kFrame + 2 * kSearch) return;        // not enough yet
        in_pos_ = double(kSearch);
        natural_ = kSearch;
        tail_.assign(kHop, 0.0f);
        primed_ = true;
    }
    std::vector<float> out(kHop);
    for (size_t made = 0; made < want; made += kHop) {
        const size_t target = size_t(in_pos_);
        if (target + kSearch + kFrame > in_.size() || natural_ + kHop > in_.size()) break;   // wait for input
        // The best fitting start near `target` (coarse steps: cheap, and good enough).
        size_t best = target;
        double best_score = -1e30;
        for (size_t k = target - kSearch; k <= target + kSearch; k += 2) {
            double score = 0;
            for (size_t j = 0; j < kHop; j += 4) score += double(in_[k + j]) * double(in_[natural_ + j]);
            if (score > best_score) {
                best_score = score;
                best = k;
            }
        }
        for (size_t j = 0; j < kHop; ++j) {
            out[j] = tail_[j] + in_[best + j] * Window(j);
            tail_[j] = in_[best + kHop + j] * Window(kHop + j);
        }
        Queue(out.data(), kHop);
        natural_ = best + kHop;
        // Move on by the simulation's speed, nudged to keep ~0.1 s of input waiting.
        const double backlog = double(in_.size()) - in_pos_;
        const double goal = double(kFrame + 2 * kSearch + kRate / 20);
        const double nudge = std::clamp(1.0 + 0.5 * (backlog - goal) / goal, 0.5, 2.0);
        in_pos_ += double(kHop) * std::clamp(speed_ * nudge, 0.05, 1.0);
        // Forget input that can't be used any more.
        const size_t oldest = std::min(natural_, size_t(in_pos_));
        const size_t used = oldest > kSearch ? oldest - kSearch : 0;
        if (used > 8192) {
            in_.erase(in_.begin(), in_.begin() + long(used));
            in_pos_ -= double(used);
            natural_ -= used;
        }
    }
}
