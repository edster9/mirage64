// ============================================================================
// Mirage 64 — virtual VGA monitor (sim/common/vga_monitor.cpp)
// See vga_monitor.h for the big picture.
// ============================================================================
#include "vga_monitor.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>

// The monitor's table of video modes it knows how to display.
// (VESA timing standards. We only need one for now, but a real monitor has dozens.)
static const VideoMode kModes[] = {
    // name                      h_tot v_tot  h_act v_act  h_bp v_bp  -hs   -vs
    {"640x480 @ 60 Hz (VESA)",   800,  525,   640,  480,   48,  33,   true, true},
};

VgaMonitor::VgaMonitor(double pixel_clock_hz) : clock_hz_(pixel_clock_hz) {
    back_.assign(size_t(width_) * height_, 0xFF000000);
    front_ = back_;
}

void VgaMonitor::Sample(bool hsync, bool vsync, uint8_t r, uint8_t g, uint8_t b) {
    // ---- 1. Watch the hsync wire for edges --------------------------------
    if (hsync != hs_.level) {
        hs_.dur[hs_.level] = clk_ - hs_.last_edge;   // how long the old level lasted
        hs_.last_edge = clk_;
        hs_.level = hsync;
        last_activity_ = clk_;
        if (status_.state == MonitorStatus::NoSignal) status_.state = MonitorStatus::Syncing;
        if (hs_.Known()) {
            if (hsync == hs_.PulseLevel()) OnHsyncPulseStart();
            else                           OnHsyncPulseEnd();
        }
    }

    // ---- 2. Watch the vsync wire for edges --------------------------------
    if (vsync != vs_.level) {
        vs_.dur[vs_.level] = clk_ - vs_.last_edge;
        vs_.last_edge = clk_;
        vs_.level = vsync;
        if (vs_.Known()) {
            if (vsync == vs_.PulseLevel()) OnVsyncPulseStart();
            else                           OnVsyncPulseEnd();
        }
    }

    // ---- 3. Paint this pixel ------------------------------------------------
    // The picture starts "back porch" clocks after the hsync pulse ends,
    // and "back porch" lines after the vsync pulse ends.
    if (status_.state == MonitorStatus::Locked && hcount_ >= 0 && vcount_ >= 0) {
        const int col = hcount_ - status_.mode->h_back;
        const int row = vcount_ - status_.mode->v_back;
        if (col >= 0 && col < width_ && row >= 0 && row < height_) {
            // The DAC: 4-bit level (0..15) -> 8-bit screen brightness (0..255).
            // 15 * 17 = 255, so the steps are spread evenly.
            back_[size_t(row) * width_ + col] =
                0xFF000000u | uint32_t(r * 17) << 16 | uint32_t(g * 17) << 8 | uint32_t(b * 17);
        }
    }
    if (hcount_ >= 0) ++hcount_;

    // ---- 4. No sync edges for 100 ms? The cable is "unplugged". ------------
    ++clk_;
    if (status_.state != MonitorStatus::NoSignal && clk_ - last_activity_ > uint64_t(clock_hz_ / 10)) {
        status_ = MonitorStatus{};               // NoSignal, counters cleared
        std::fill(front_.begin(), front_.end(), 0xFF000000);
        hs_ = vs_ = SyncTracker{};
        hcount_ = vcount_ = -1;
    }
}

void VgaMonitor::OnHsyncPulseStart() {
    status_.h_total = int(clk_ - last_hs_start_);   // clocks per line
    last_hs_start_ = clk_;
    ++lines_since_vs_;
}

void VgaMonitor::OnHsyncPulseEnd() {
    hcount_ = 0;                                    // a new line begins (back porch first)
    if (vcount_ >= 0) ++vcount_;
}

void VgaMonitor::OnVsyncPulseStart() {
    // A frame just ended: measure it, check the mode, and show it.
    status_.v_total = lines_since_vs_;
    status_.hsync_neg = !hs_.PulseLevel();
    status_.vsync_neg = !vs_.PulseLevel();
    if (status_.h_total > 0) status_.h_freq_hz = clock_hz_ / status_.h_total;
    if (last_vs_start_ > 0) status_.v_freq_hz = clock_hz_ / double(clk_ - last_vs_start_);
    lines_since_vs_ = 0;
    last_vs_start_ = clk_;

    Relock();

    if (status_.state == MonitorStatus::Locked) {
        front_ = back_;                             // show the finished frame
        ++status_.frames;
    }
}

void VgaMonitor::OnVsyncPulseEnd() {
    vcount_ = 0;                                    // top of a new frame (back porch first)
}

// Compare the measured timing with the mode table.
void VgaMonitor::Relock() {
    auto matches = [&](const VideoMode& m) {
        return std::abs(status_.h_total - m.h_total) <= 1 &&
               std::abs(status_.v_total - m.v_total) <= 1 &&
               status_.hsync_neg == m.hsync_neg && status_.vsync_neg == m.vsync_neg;
    };

    // Already locked and still matching: nothing to do.
    if (status_.state == MonitorStatus::Locked && matches(*status_.mode)) {
        mismatches_ = 0;
        return;
    }
    // Locked, but this frame looked wrong: tolerate one odd frame (e.g. a reset).
    if (status_.state == MonitorStatus::Locked && ++mismatches_ < 2) return;

    mismatches_ = 0;
    for (const VideoMode& m : kModes) {
        if (matches(m)) {
            status_.state = MonitorStatus::Locked;
            status_.mode = &m;
            if (width_ != m.h_active || height_ != m.v_active) {
                width_ = m.h_active;
                height_ = m.v_active;
                back_.assign(size_t(width_) * height_, 0xFF000000);
                front_ = back_;
            }
            return;
        }
    }
    status_.state = MonitorStatus::OutOfRange;
    status_.mode = nullptr;
    std::fill(front_.begin(), front_.end(), 0xFF000000);
}

std::string MonitorStatus::Describe() const {
    char buf[160];
    switch (state) {
        case NoSignal:
            return "NO SIGNAL";
        case Syncing:
            return "Syncing...";
        case OutOfRange:
            std::snprintf(buf, sizeof buf, "OUT OF RANGE  (%d clocks/line, %d lines/frame, sync %c/%c)",
                          h_total, v_total, hsync_neg ? '-' : '+', vsync_neg ? '-' : '+');
            return buf;
        case Locked:
            std::snprintf(buf, sizeof buf, "%s   H %.2f kHz   V %.2f Hz   sync %c/%c",
                          mode->name, h_freq_hz / 1000.0, v_freq_hz,
                          hsync_neg ? '-' : '+', vsync_neg ? '-' : '+');
            return buf;
    }
    return "";
}
