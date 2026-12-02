// ============================================================================
// Mirage 64 — virtual VGA monitor (sim/common/vga_monitor.h)
// ============================================================================
// Behaves like a real (digital) VGA monitor. It sees ONLY the cable:
// hsync, vsync and the red/green/blue levels, sampled once per pixel clock.
// It never looks inside the hardware (no beam_x / beam_y!).
//
// What a real monitor does, and what this class does:
//   1. Find the sync pulses. The pulse is the SHORT part of each sync signal,
//      so the polarity (active-low or active-high) is detected, not assumed.
//   2. Measure the timing: clocks per line, lines per frame.
//   3. Look that timing up in a table of known video modes ("mode detection").
//      Unknown timing -> "OUT OF RANGE", no sync at all -> "NO SIGNAL".
//   4. Place each pixel: count from the END of each sync pulse, skip the
//      mode's back porch, and what follows is the visible picture.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>
#include <vector>

// A video mode the monitor knows (a tiny version of a monitor's mode table).
struct VideoMode {
    const char* name;
    int h_total, v_total;      // clocks per line, lines per frame
    int h_active, v_active;    // visible pixels per line, visible lines
    int h_back, v_back;        // back porch: clocks / lines between sync end and picture
    bool hsync_neg, vsync_neg; // sync polarity (true = pulse is LOW)
};

struct MonitorStatus {
    enum State { NoSignal, Syncing, OutOfRange, Locked } state = NoSignal;
    const VideoMode* mode = nullptr;   // when Locked
    int h_total = 0, v_total = 0;      // measured timing
    bool hsync_neg = false, vsync_neg = false;
    double h_freq_hz = 0, v_freq_hz = 0;
    uint64_t frames = 0;               // complete frames displayed
    std::string Describe() const;      // human-readable, like a monitor's on-screen display
};

class VgaMonitor {
public:
    explicit VgaMonitor(double pixel_clock_hz);

    // Called once per pixel clock with the current cable levels.
    // Colors are the 4-bit DAC values (0..15).
    void Sample(bool hsync, bool vsync, uint8_t r, uint8_t g, uint8_t b);

    const MonitorStatus& Status() const { return status_; }

    // The last COMPLETE frame (0xAARRGGBB pixels). Width/height follow the mode.
    const std::vector<uint32_t>& Frame() const { return front_; }
    int Width() const { return width_; }
    int Height() const { return height_; }
    uint64_t FrameSerial() const { return status_.frames; }

    // The frame being drawn RIGHT NOW (complete above the beam, previous frame
    // below it). Useful when the clock is paused mid-frame.
    const std::vector<uint32_t>& LiveFrame() const { return back_; }
    // Beam position in picture coordinates. Outside 0..Width-1 / 0..Height-1
    // while in the porches or sync; -1 if the monitor isn't locked.
    int BeamColumn() const { return status_.mode && hcount_ >= 0 ? hcount_ - status_.mode->h_back : -1; }
    int BeamRow() const { return status_.mode && vcount_ >= 0 ? vcount_ - status_.mode->v_back : -1; }

private:
    // Edge/pulse detector for one sync wire, measured in pixel clocks.
    struct SyncTracker {
        bool level = true;          // current wire level
        uint64_t last_edge = 0;     // clock count at the last edge
        uint64_t dur[2] = {0, 0};   // duration of the last LOW [0] and HIGH [1] period
        bool PulseLevel() const { return dur[1] < dur[0]; }  // the shorter level is the pulse
        bool Known() const { return dur[0] && dur[1]; }
    };

    void OnHsyncPulseStart();
    void OnHsyncPulseEnd();
    void OnVsyncPulseStart();
    void OnVsyncPulseEnd();
    void Relock();

    double clock_hz_;
    uint64_t clk_ = 0;              // pixel clocks seen

    SyncTracker hs_, vs_;
    uint64_t last_hs_start_ = 0, last_vs_start_ = 0;
    int lines_since_vs_ = 0;        // lines counted since the last vsync pulse started

    // Beam position as the monitor sees it.
    int hcount_ = -1;               // clocks since the hsync pulse ended
    int vcount_ = -1;               // lines since the vsync pulse ended

    MonitorStatus status_;
    int mismatches_ = 0;            // consecutive frames whose timing didn't match the locked mode
    int width_ = 640, height_ = 480;
    std::vector<uint32_t> back_, front_;   // drawing into back_, showing front_
    uint64_t last_activity_ = 0;
};
