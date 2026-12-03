// ============================================================================
// Mirage 64 — the simulation host (sim/common/sim_host.h)
// ============================================================================
// Runs the Machine for a GUI, in one of two ways:
//
//   THREADED (native; browsers that allow shared memory)
//
//     SIM THREAD                          GUI THREAD
//     owns the Machine                    owns the window + panels
//     ticks the clock in batches          60x/s: Exchange(), then draw
//          │                                     │
//          └──── mailbox (mutex-protected) ──────┘
//                controls  →  sim     (run/pause, switches, stops, steps, pokes, typed keys)
//                snapshot  →  GUI     (registers, memory, nets, logic analyzer...)
//                picture   →  GUI     (last complete frame, or the frame in progress when paused)
//                serial    ↔  both
//
//     Drawing never steals time from the hardware: the simulation has a CPU
//     core to itself. (In a browser the sim thread is a Web Worker.)
//
//   SINGLE-THREADED (browsers without shared memory)
//
//     The GUI calls Pump(budget) once per frame: the same simulation loop runs
//     for that long, then the panels are drawn. Simpler, but drawing time is
//     time the hardware stands still.
//
// The GUI code is the same either way: Exchange() once per frame.
// ============================================================================
#pragma once

#include <atomic>
#include <chrono>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "disasm.h"
#include "link_server.h"
#include "ui.h"

// The monitor picture handed to the GUI.
struct Picture {
    std::vector<uint32_t> pixels;     // ARGB, w x h
    int w = 640, h = 480;
};

class SimHost {
public:
    SimHost(const Symbols& syms, int argc, char** argv, bool threaded);
    ~SimHost();
    SimHost(const SimHost&) = delete;
    SimHost& operator=(const SimHost&) = delete;

    // GUI side, once per frame. Hands over `controls` (one-shot requests such as
    // steps, pokes and typed bytes are consumed), takes the newest snapshot (with
    // measured speeds filled in), the picture if a new one is ready (returns
    // true), and the bytes the Mirage 64 sent over serial.
    bool Exchange(UiControls& controls, UiSnapshot& snap, Picture& pic, std::string& received);
    // GUI side: the sound samples from the audio pins since the last call.
    void TakeAudio(std::vector<int16_t>& out);

    // Single-threaded mode: simulate for up to `budget` seconds of wall time.
    void Pump(double budget_seconds);

    bool Threaded() const { return threaded_; }

    // Where a new card goes when "New card" is asked for with no file given.
    void SetDefaultCard(const std::string& path) { default_card_ = path; }

private:
    using Clock = std::chrono::steady_clock;

    void ThreadMain();
    void SdService(Machine& m, bool paused);   // the SD card panel's requests + listing
    std::string FromMirage(Machine& m);        // its serial output: to m64 if connected, else returned
    // One round: pick up controls, run a batch (or carry out steps), throttle,
    // publish. Returns false when there is nothing more to do right now
    // (paused, or ahead of real time) — Pump() stops there; the thread sleeps.
    bool Step(bool may_sleep, bool force_publish);

    const Symbols& syms_;
    int argc_;
    char** argv_;
    bool threaded_;

    // ---- The mailbox (only touched while holding mtx_) --------------------
    std::mutex mtx_;
    UiControls controls_;             // GUI writes, sim reads (sim may set running=false on a stop)
    UiSnapshot snapshot_;             // sim writes, GUI reads
    Picture picture_;                 // sim writes, GUI reads
    uint64_t picture_serial_ = 0;
    std::string serial_out_;          // sim writes (received from the Mirage 64), GUI takes
    std::vector<int16_t> audio_box_;  // sim writes (the audio pins' samples), GUI takes
    std::vector<int16_t> audio_tmp_;
    std::atomic<bool> quit_{false};

    // ---- Simulation side (sim thread / Pump only) ---------------------------
    std::unique_ptr<Machine> m_;
    Clock::time_point anchor_time_;
    uint64_t anchor_cycles_ = 0;
    uint64_t published_frame_ = ~0ull, published_live_at_ = ~0ull;
    Clock::time_point last_publish_;
    StopEvent last_stop_;
    uint64_t stop_serial_ = 0;
    UiSnapshot work_snap_;            // filled outside the lock, then swapped in

    // SD card panel (simulation side)
    std::vector<SdRequest> sd_pending_;
    uint64_t sd_last_bytes_ = 0, sd_listed_changes_ = ~0ull;
    int sd_idle_ = 0;
    bool sd_relist_ = true;
    std::string sd_dir_ = "/", sd_message_, sd_got_name_, default_card_, last_image_;
    std::vector<SdEntry> sd_list_;
    std::vector<uint8_t> sd_got_data_;

    // Mirage Link: the virtual adapter offered to m64 over TCP (Phase 8b)
    LinkServer link_;
    uint64_t sd_message_serial_ = 0, sd_got_serial_ = 0, sd_free_kb_ = 0;
    std::thread thread_;

    // ---- GUI side (Exchange only) ---------------------------------------------
    uint64_t shown_picture_ = 0, seen_stop_serial_ = 0;
    Clock::time_point speed_t0_ = Clock::now();
    uint64_t speed_cycles0_ = 0, cpu_cycles0_ = 0;
    double speed_hz_ = 0, cpu_hz_ = 0;
};
