// ============================================================================
// Mirage 64 — WAV files (sim/common/wav.h)
// ============================================================================
// The simplest sound file there is: a 44-byte header ("RIFF", "WAVE", the
// format, the length) and then the samples, 16-bit little-endian. Every
// audio program on every PC plays it.
// ============================================================================
#pragma once

#include <cstdint>
#include <vector>

inline std::vector<uint8_t> MakeWav(const std::vector<int16_t>& samples, int rate, int channels = 1) {
    std::vector<uint8_t> w;
    auto u32 = [&](uint32_t v) { for (int i = 0; i < 4; ++i) w.push_back(uint8_t(v >> (8 * i))); };
    auto u16 = [&](uint16_t v) { w.push_back(uint8_t(v)); w.push_back(uint8_t(v >> 8)); };
    auto tag = [&](const char* t) { w.insert(w.end(), t, t + 4); };
    const uint32_t data_bytes = uint32_t(samples.size() * 2);
    tag("RIFF");
    u32(36 + data_bytes);
    tag("WAVE");
    tag("fmt ");
    u32(16);                                     // the format block's size
    u16(1);                                      // PCM: plain samples
    u16(uint16_t(channels));
    u32(uint32_t(rate));
    u32(uint32_t(rate * channels * 2));          // bytes per second
    u16(uint16_t(channels * 2));                 // bytes per frame
    u16(16);                                     // bits per sample
    tag("data");
    u32(data_bytes);
    for (int16_t s : samples) u16(uint16_t(s));
    return w;
}
