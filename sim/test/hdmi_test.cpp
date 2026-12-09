// ============================================================================
// Mirage 64 — HDMI with sound, checked like a TV would (sim/test/hdmi_test.cpp)
// ============================================================================
// `make test-hdmi`. Drives boards/primer25k/hdmi_encode.v with 640x480 timing, a
// known picture and a known stream of sound samples (at the sound chip's rate),
// then DECODES the 10-bit words the way an HDMI receiver does: it finds the
// preambles and guard bands, decodes the picture (TMDS) and the data islands
// (TERC4), checks every packet's error correction, the InfoFrames' checksums,
// N and CTS, and that every sound sample arrives, in order, with the right
// parity and channel-status bits. What it can't check: that a real TV agrees.
//
// `make test-hdmi-sound`: the same, but the sound is a RECORDING of the real
// sound chip playing MIRAGE PATROL's music (sim/test/audio_rec.cpp: every sample
// at the clock it came out on); the decoded sound is saved as a WAV next to the
// original, and must be the same, sample for sample.
// ============================================================================
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

#include "Vhdmi_encode.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

// ---- What a receiver knows ----------------------------------------------------------
static const uint16_t kCtrl[4] = {0b1101010100, 0b0010101011, 0b0101010100, 0b1010101011};
static const uint16_t kTerc4[16] = {0b1010011100, 0b1001100011, 0b1011100100, 0b1011100010,
                                    0b0101110001, 0b0100011110, 0b0110001110, 0b0100111100,
                                    0b1011001100, 0b0100111001, 0b0110011100, 0b1011000110,
                                    0b1010001110, 0b1001110001, 0b0101100011, 0b1011000011};
static int CtrlOf(uint16_t w) {
    for (int i = 0; i < 4; ++i) if (kCtrl[i] == w) return i;
    return -1;
}
static int Terc4Of(uint16_t w) {
    for (int i = 0; i < 16; ++i) if (kTerc4[i] == w) return i;
    return -1;
}
static int TmdsDecode(uint16_t w) {               // 10 bits -> 8
    uint8_t d = uint8_t(w & 0xFF);
    if (w & 0x200) d = uint8_t(~d);
    uint8_t out = d & 1;
    for (int i = 1; i < 8; ++i) {
        const int b = ((d >> i) ^ (d >> (i - 1))) & 1;
        out |= uint8_t(((w & 0x100) ? b : !b) << i);
    }
    return out;
}
static uint8_t Bch(const std::vector<int>& bits) {   // HDMI's BCH: G(x) = 1 + x^6 + x^7 + x^8
    uint8_t e = 0;
    for (int b : bits) e = uint8_t((e >> 1) ^ (((e ^ b) & 1) ? 0x83 : 0));
    return e;
}

static void WriteWav(const char* path, const std::vector<int>& s) {
    FILE* f = std::fopen(path, "wb");
    if (!f) return;
    auto u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
    auto u16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
    const uint32_t bytes = uint32_t(s.size() * 2);
    std::fwrite("RIFF", 1, 4, f); u32(36 + bytes); std::fwrite("WAVEfmt ", 1, 8, f);
    u32(16); u16(1); u16(1); u32(48000); u32(96000); u16(2); u16(16);
    std::fwrite("data", 1, 4, f); u32(bytes);
    for (int v : s) u16(uint16_t(v));
    std::fclose(f);
}

int main(int argc, char** argv) {
    // A recording of the sound chip (audio_rec): "clocks since the last sample, sample" a line
    std::vector<std::pair<long, int>> rec;
    if (argc > 1 && argv[1][0] != '+') {
        FILE* f = std::fopen(argv[1], "r");
        if (!f) { std::printf("no recording %s\n", argv[1]); return 1; }
        long d; int v;
        while (std::fscanf(f, "%ld %d", &d, &v) == 2) rec.push_back({d, v});
        std::fclose(f);
        std::printf("The recording: %zu samples of the real sound chip\n", rec.size());
    }
    Verilated::commandArgs(argc, argv);
    Vhdmi_encode t;
    t.reset = 1;
    t.clk = 0;
    t.eval();

    // The sound we send: a known sequence, at the sound chip's rate (48 kHz of 25.175 MHz)
    std::vector<int> sent, got;
    uint64_t acc = 0;
    auto sample_n = [](int n) { return (n * 1103 + 7) & 0xFFFF; };

    // What the receiver found
    int frames = 0, video_lines = 0, bad_pixels = 0, line_px = 0, bad_lines = 0;
    int packets = 0, bch_bad = 0, terc_bad = 0, guard_bad = 0, struct_bad = 0;
    int n_null = 0, n_acr = 0, n_audio = 0, n_avi = 0, n_aif = 0, n_other = 0;
    int acr_bad = 0, avi_bad = 0, aif_bad = 0, parity_bad = 0, lr_bad = 0, cs_bad = 0, b_bad = 0;
    int avi_per_frame_bad = 0, aif_per_frame_bad = 0, avi_this = 0, aif_this = 0;
    int ctrl_run = 0, short_ctrl = 0;
    int vline = -1;                                // active line number since vsync (-1: not yet)
    bool vs_prev = true;
    enum { CTRL, VGUARD, VIDEO, DLEAD, DATA, DTRAIL } st = CTRL;
    int guard_n = 0, pre_c1 = -1, pre_c2 = -1, pre_n = 0;
    std::vector<uint8_t> n0, n1, n2;              // a data island's nibbles
    long frame_idx = 0;                            // IEC 60958 frame of the next sample received

    const int kW = 800, kH = 525;
    long clocks = long(kW) * kH * 4 + 5000;        // 4 frames
    long rec_total = 0;
    for (auto& p : rec) rec_total += p.first;
    if (!rec.empty()) clocks = rec_total + long(kW) * kH + 5000;
    size_t rec_i = 0;
    long rec_next = rec.empty() ? 0 : 40 + rec[0].first;
    int x = 0, y = 0;
    for (long c = 0; c < clocks; ++c) {
        // ---- the source: inputs for this clock ----
        t.reset = c < 4;
        t.de = (x < 640 && y < 480);
        t.hsync_n = !(x >= 656 && x < 752);
        t.vsync_n = !(y >= 490 && y < 492);
        t.r = x & 15; t.g = y & 15; t.b = (x >> 4) & 15;
        t.audio_valid = 0;
        if (!rec.empty()) {                         // the recording, at its own clocks
            if (rec_i < rec.size() && c == rec_next) {
                t.audio_valid = 1;
                t.audio_sample = uint16_t(rec[rec_i].second);
                sent.push_back(t.audio_sample);
                if (++rec_i < rec.size()) rec_next += rec[rec_i].first;
            }
        } else {
            acc += 48000;
            if (acc >= 25175000) {
                acc -= 25175000;
                t.audio_valid = 1;
                t.audio_sample = uint16_t(sample_n(int(sent.size())));
                if (c >= 4) sent.push_back(t.audio_sample);
            }
        }
        t.clk = 1; t.eval();
        t.clk = 0; t.eval();
        if (++x == kW) { x = 0; if (++y == kH) y = 0; }
        if (c < 40) continue;

        // ---- the receiver: this clock's words ----
        const uint16_t w0 = t.q0, w1 = t.q1, w2 = t.q2;
        const int c0 = CtrlOf(w0), c1 = CtrlOf(w1), c2 = CtrlOf(w2);
        const bool all_ctrl = c0 >= 0 && c1 >= 0 && c2 >= 0;
        switch (st) {
        case CTRL:
            if (all_ctrl) {
                const bool vs = (c0 >> 1) & 1;
                if (vs_prev && !vs) {               // a new frame
                    ++frames; vline = 0;
                    if (frames > 1) {
                        if (avi_this != 1) ++avi_per_frame_bad;
                        if (aif_this != 1) ++aif_per_frame_bad;
                    }
                    avi_this = aif_this = 0;
                }
                vs_prev = vs;
                ++ctrl_run;
                if (c1 == pre_c1 && c2 == pre_c2) ++pre_n; else { pre_c1 = c1; pre_c2 = c2; pre_n = 1; }
            } else {
                if (ctrl_run < 12 && frames > 0) { ++short_ctrl; if (short_ctrl < 4) std::printf("    short control %d at clock %ld\n", ctrl_run, c); }
                ctrl_run = 0;
                if (pre_n >= 8 && pre_c1 == 1 && pre_c2 == 0) {          // video preamble
                    st = VGUARD; guard_n = 0;
                } else if (pre_n >= 8 && pre_c1 == 1 && pre_c2 == 1) {   // data island preamble
                    st = DLEAD; guard_n = 0;
                } else { if (frames > 0) { ++struct_bad; if (struct_bad < 4) std::printf("    no preamble at clock %ld (run %d c1 %d c2 %d)\n", c, pre_n, pre_c1, pre_c2); } break; }
                pre_n = 0; pre_c1 = pre_c2 = -1;
                if (st == VGUARD) {
                    if (!(w0 == 0b1011001100 && w1 == 0b0100110011 && w2 == 0b1011001100)) ++guard_bad;
                    guard_n = 1;
                } else {
                    const int g0 = Terc4Of(w0);
                    if (!(g0 >= 12 && w1 == 0b0100110011 && w2 == 0b0100110011)) ++guard_bad;
                    guard_n = 1;
                }
            }
            break;
        case VGUARD:
            if (!(w0 == 0b1011001100 && w1 == 0b0100110011 && w2 == 0b1011001100)) ++guard_bad;
            if (++guard_n == 2) { st = VIDEO; line_px = 0; }
            break;
        case VIDEO:
            if (all_ctrl) {
                if (line_px != 640) ++bad_lines;
                ++video_lines;
                if (vline >= 0) ++vline;
                st = CTRL; ctrl_run = 1; pre_n = 1; pre_c1 = c1; pre_c2 = c2;
                break;
            }
            if (vline >= 0) {
                const int b = TmdsDecode(w0), g = TmdsDecode(w1), r = TmdsDecode(w2);
                const int ex = line_px, ey = vline;
                const int er = ex & 15, eg = ey & 15, eb = (ex >> 4) & 15;
                if (r != (er << 4 | er) || g != (eg << 4 | eg) || b != (eb << 4 | eb)) ++bad_pixels;
            }
            ++line_px;
            break;
        case DLEAD: {
            const int g0 = Terc4Of(w0);
            if (!(g0 >= 12 && w1 == 0b0100110011 && w2 == 0b0100110011)) ++guard_bad;
            if (++guard_n == 2) { st = DATA; n0.clear(); n1.clear(); n2.clear(); }
            break;
        }
        case DATA: {
            if (w1 == 0b0100110011 && w2 == 0b0100110011) {   // the trailing guard band
                if (n0.size() % 32) { ++struct_bad; }
                for (size_t p = 0; p + 32 <= n0.size(); p += 32) {
                    ++packets;
                    std::vector<int> hb, sb[4];
                    for (int i = 0; i < 32; ++i) hb.push_back((n0[p + i] >> 2) & 1);
                    for (int i = 0; i < 32; ++i)
                        for (int s = 0; s < 4; ++s) {
                            sb[s].push_back((n1[p + i] >> s) & 1);
                            sb[s].push_back((n2[p + i] >> s) & 1);
                        }
                    // error correction
                    std::vector<int> hd(hb.begin(), hb.begin() + 24);
                    uint8_t hp = 0;
                    for (int i = 0; i < 8; ++i) hp |= uint8_t(hb[24 + i] << i);
                    if (Bch(hd) != hp) ++bch_bad;
                    uint8_t sbytes[4][7] = {};
                    for (int s = 0; s < 4; ++s) {
                        std::vector<int> d(sb[s].begin(), sb[s].begin() + 56);
                        uint8_t sp = 0;
                        for (int i = 0; i < 8; ++i) sp |= uint8_t(sb[s][56 + i] << i);
                        if (Bch(d) != sp) ++bch_bad;
                        for (int i = 0; i < 56; ++i) sbytes[s][i / 8] |= uint8_t(d[i] << (i % 8));
                    }
                    uint8_t h[3] = {};
                    for (int i = 0; i < 24; ++i) h[i / 8] |= uint8_t(hd[i] << (i % 8));
                    // channel 0, bit 3: 1 (bits 0/1 are the syncs)
                    for (int i = 0; i < 32; ++i) if (!((n0[p + i] >> 3) & 1)) ++struct_bad;
                    switch (h[0]) {
                    case 0x00: ++n_null; break;
                    case 0x01: {
                        ++n_acr;
                        for (int s = 0; s < 4; ++s) {
                            const uint8_t* b = sbytes[s];
                            const long cts = long(b[1] & 15) << 16 | b[2] << 8 | b[3];
                            const long n = long(b[4] & 15) << 16 | b[5] << 8 | b[6];
                            if (cts != 25175 || n != 6144) ++acr_bad;
                        }
                        break;
                    }
                    case 0x02: {
                        ++n_audio;
                        if (h[1] != 0x0F) ++struct_bad;
                        for (int s = 0; s < 4; ++s) {
                            const uint8_t* b = sbytes[s];
                            const long L = b[0] | b[1] << 8 | long(b[2]) << 16;
                            const long R = b[3] | b[4] << 8 | long(b[5]) << 16;
                            if (L != R) ++lr_bad;
                            got.push_back(int(L >> 8));
                            const int f = int(frame_idx % 192);
                            const int cl = (b[6] >> 2) & 1, cr = (b[6] >> 6) & 1;
                            const int exl = (f == 20 || f == 25 || f == 33), exr = (f == 21 || f == 25 || f == 33);
                            if (cl != exl || cr != exr) ++cs_bad;
                            int pl = 0, pr = 0;
                            for (int i = 0; i < 24; ++i) { pl ^= (L >> i) & 1; pr ^= (R >> i) & 1; }
                            pl ^= __builtin_parity(b[6] & 7u);           // + V, U, C
                            pr ^= __builtin_parity((b[6] >> 4) & 7u);
                            if (pl != ((b[6] >> 3) & 1) || pr != ((b[6] >> 7) & 1)) ++parity_bad;
                            const int bflag = (h[2] >> (4 + s)) & 1;
                            if (bflag != (f == 0)) ++b_bad;
                            ++frame_idx;
                        }
                        break;
                    }
                    case 0x82: {
                        ++n_avi; ++avi_this;
                        unsigned sum = h[0] + h[1] + h[2];
                        for (int i = 0; i < 7; ++i) sum += sbytes[0][i] + sbytes[1][i];
                        if ((sum & 255) || h[1] != 2 || h[2] != 13 || sbytes[0][4] != 1 || sbytes[0][2] != 0x18) ++avi_bad;   // VIC 1, 4:3
                        break;
                    }
                    case 0x84: {
                        ++n_aif; ++aif_this;
                        unsigned sum = h[0] + h[1] + h[2];
                        for (int i = 0; i < 7; ++i) sum += sbytes[0][i] + sbytes[1][i];
                        if ((sum & 255) || h[1] != 1 || h[2] != 10 || sbytes[0][1] != 1) ++aif_bad;
                        break;
                    }
                    default: ++n_other;
                    }
                }
                if (Terc4Of(w0) < 12) ++guard_bad;
                st = DTRAIL;               // the guard band's second word comes next
                break;
            }
            const int a = Terc4Of(w0), b = Terc4Of(w1), d = Terc4Of(w2);
            if (a < 0 || b < 0 || d < 0) { ++terc_bad; break; }
            n0.push_back(uint8_t(a)); n1.push_back(uint8_t(b)); n2.push_back(uint8_t(d));
            break;
        }
        case DTRAIL:
            if (!(Terc4Of(w0) >= 12 && w1 == 0b0100110011 && w2 == 0b0100110011)) ++guard_bad;
            st = CTRL; ctrl_run = 0; pre_n = 0; pre_c1 = pre_c2 = -1;
            break;
        }
    }

    std::printf("HDMI with sound: %d frames, %d lines of picture, %d packets\n", frames, video_lines, packets);
    std::printf("  packets: %d null, %d clock (ACR), %d sound, %d AVI, %d audio InfoFrames, %d other\n",
                n_null, n_acr, n_audio, n_avi, n_aif, n_other);
    Check(frames >= 3 && bad_lines == 0 && video_lines >= 3 * 480, "every line of picture: 640 pixels");
    Check(bad_pixels == 0, "every pixel decodes to the color sent (" + std::to_string(bad_pixels) + " wrong)");
    Check(guard_bad == 0 && struct_bad == 0, "preambles, guard bands and packet framing as HDMI wants them");
    Check(short_ctrl == 0, "control periods at least 12 pixels long");
    Check(terc_bad == 0, "every data island word is a TERC4 word");
    Check(bch_bad == 0, "every header and subpacket passes its BCH check");
    Check(n_other == 0 && avi_bad == 0 && aif_bad == 0, "InfoFrames: type, version, length, checksum, VIC 1 (4:3), 2 channels");
    Check(avi_per_frame_bad == 0 && aif_per_frame_bad == 0, "one AVI and one audio InfoFrame every frame");
    Check(n_acr > 300 && acr_bad == 0, "audio clock regeneration: N 6144, CTS 25175");
    bool order_ok = got.size() + 8 >= sent.size() && !got.empty();
    for (size_t i = 0; i < got.size() && order_ok; ++i)
        if (i >= sent.size() || got[i] != sent[i]) {
            std::printf("    sample %zu: got %04X, sent %04X\n", i, got[i], i < sent.size() ? sent[i] : 0);
            order_ok = false;
        }
    Check(order_ok, "every sound sample arrives, in order (" + std::to_string(got.size()) + " of " +
                        std::to_string(sent.size()) + " sent)");
    Check(lr_bad == 0, "left = right (mono)");
    if (!rec.empty()) {
        std::vector<int> a, b;
        for (int v : sent) a.push_back(int16_t(v));
        for (int v : got) b.push_back(int16_t(v));
        WriteWav("build/test/hdmi_sound_original.wav", a);
        WriteWav("build/test/hdmi_sound_decoded.wav", b);
        int lo = 0, hi = 0;
        for (int v : a) { if (v < lo) lo = v; if (v > hi) hi = v; }
        Check(hi - lo > 1000, "the recording is music, not silence (from " + std::to_string(lo) + " to " +
                                  std::to_string(hi) + ")");
        std::printf("    saved build/test/hdmi_sound_original.wav and hdmi_sound_decoded.wav\n");
    }
    Check(parity_bad == 0 && cs_bad == 0 && b_bad == 0,
          "IEC 60958: even parity, channel status (48 kHz, 16-bit, left/right), block starts");
    std::printf(g_failures ? "FAILED: %d\n" : "All HDMI checks passed.\n", g_failures);
    return g_failures ? 1 : 0;
}
