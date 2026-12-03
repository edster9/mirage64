// ============================================================================
// Mirage 64 — the simulation host (sim/common/sim_host.cpp)
// ============================================================================
#include "sim_host.h"

#include "machine.h"

using Seconds = std::chrono::duration<double>;

static constexpr uint64_t kBatch = 8192;      // ~0.33 ms of hardware time per batch

SimHost::SimHost(const Symbols& syms, int argc, char** argv, bool threaded)
    : syms_(syms), argc_(argc), argv_(argv), threaded_(threaded) {
    if (threaded_) {
        // The Machine is built on the sim thread, which then owns it.
        thread_ = std::thread(&SimHost::ThreadMain, this);
    } else {
        m_ = std::make_unique<Machine>(argc_, argv_);
        m_->Reset();
        anchor_time_ = last_publish_ = Clock::now();
        anchor_cycles_ = m_->Cycles();
    }
}

SimHost::~SimHost() {
    quit_ = true;
    if (thread_.joinable()) thread_.join();
}

void SimHost::ThreadMain() {
    m_ = std::make_unique<Machine>(argc_, argv_);
    m_->Reset();
    anchor_time_ = last_publish_ = Clock::now();
    anchor_cycles_ = m_->Cycles();
    while (!quit_) Step(true, false);
    m_.reset();
}

void SimHost::Pump(double budget_seconds) {
    const auto deadline = Clock::now() + std::chrono::duration_cast<Clock::duration>(Seconds(budget_seconds));
    while (Clock::now() < deadline)
        if (!Step(false, false)) break;
    Step(false, true);                     // the GUI draws next: give it the latest state
}

bool SimHost::Step(bool may_sleep, bool force_publish) {
    Machine& m = *m_;

    // 1. Pick up the user's latest wishes (and consume the one-shot requests).
    UiControls c;
    {
        std::lock_guard<std::mutex> lock(mtx_);
        serial_out_ += m.Serial().TakeReceived();   // the Mirage 64 said something
        c = controls_;
        controls_.serial_in.clear();
        controls_.key_events.clear();
        controls_.reset_pressed = false;
        controls_.step_clocks = 0;
        controls_.step_cpu = controls_.step_instr = controls_.step_over = controls_.step_out = 0;
        controls_.pokes.clear();
    }
    m.SetSwitches(uint8_t(c.switches));
    m.Analyzer().enabled = c.la_enabled;
    if (c.reset_pressed) m.Reset();

    // 2. Run the clock (or carry out step requests while paused).
    const bool had_pokes = !c.pokes.empty();
    StopEvent ev = ApplyRequests(m, c);
    const bool acted = ev.kind != StopEvent::None || had_pokes || c.reset_pressed;
    bool more = true;
    if (c.running) {
        const StopEvent run_ev = RunMachine(m, c, kBatch);
        if (run_ev.kind != StopEvent::None) ev = run_ev;
    } else if (!acted) {
        if (may_sleep) std::this_thread::sleep_for(std::chrono::milliseconds(2));
        more = false;
    }
    const bool stopped = ev.kind != StopEvent::None;
    if (stopped) {
        last_stop_ = ev;
        ++stop_serial_;
        more = false;
    }

    // 3. Throttle: never let simulated time get ahead of real time.
    auto now = Clock::now();
    if (c.running && c.throttle && !stopped) {
        const double sim_s = double(m.Cycles() - anchor_cycles_) / kClockHz;
        const double wall_s = Seconds(now - anchor_time_).count();
        if (sim_s > wall_s) {
            if (may_sleep) std::this_thread::sleep_for(Seconds(sim_s - wall_s));
            more = false;
        } else if (wall_s - sim_s > 0.1) {
            // Fallen behind real time: don't sprint to "catch up"; restart the clock.
            anchor_time_ = now;
            anchor_cycles_ = m.Cycles();
        }
    } else {
        anchor_time_ = now;
        anchor_cycles_ = m.Cycles();
    }

    // 4. Publish — at most ~60x/s, but immediately after a stop or a step.
    const bool paused = !c.running || stopped;
    if (!force_publish && !stopped && !acted && Seconds(Clock::now() - last_publish_).count() < 0.015) return more;
    last_publish_ = Clock::now();
    FillSnapshot(m, c, work_snap_, &syms_);      // the heavy part, outside the lock
    work_snap_.last_stop = last_stop_;
    work_snap_.stop_serial = stop_serial_;

    std::lock_guard<std::mutex> lock(mtx_);
    serial_out_ += m.Serial().TakeReceived();
    if (stopped) controls_.running = false;      // a breakpoint/watchpoint/step pauses the machine
    std::swap(snapshot_, work_snap_);
    // Monitor picture: completed frames while running; the frame in progress while paused.
    if (paused && c.show_live_frame) {
        if (published_live_at_ != m.Cycles()) {
            published_live_at_ = m.Cycles();
            picture_.pixels = m.Monitor().LiveFrame();
            picture_.w = m.Monitor().Width();
            picture_.h = m.Monitor().Height();
            ++picture_serial_;
        }
    } else if (m.Monitor().FrameSerial() != published_frame_) {
        published_frame_ = m.Monitor().FrameSerial();
        published_live_at_ = ~0ull;
        picture_.pixels = m.Monitor().Frame();
        picture_.w = m.Monitor().Width();
        picture_.h = m.Monitor().Height();
        ++picture_serial_;
    }
    return more;
}

bool SimHost::Exchange(UiControls& controls, UiSnapshot& snap, Picture& pic, std::string& received) {
    bool new_picture = false;
    {
        std::lock_guard<std::mutex> lock(mtx_);
        snap = snapshot_;
        // The sim paused itself (breakpoint, watchpoint, step): follow it.
        if (snap.stop_serial != seen_stop_serial_) {
            seen_stop_serial_ = snap.stop_serial;
            controls.running = false;
        }
        // Hand over our settings; ADD our one-shot requests to any not yet consumed.
        UiControls& s = controls_;
        const uint64_t clocks = s.step_clocks + controls.step_clocks;
        const int cpu = s.step_cpu + controls.step_cpu, ins = s.step_instr + controls.step_instr,
                  over = s.step_over + controls.step_over, out = s.step_out + controls.step_out;
        const bool rst = s.reset_pressed || controls.reset_pressed;
        auto pokes = s.pokes;
        pokes.insert(pokes.end(), controls.pokes.begin(), controls.pokes.end());
        auto keys = s.key_events;
        keys.insert(keys.end(), controls.key_events.begin(), controls.key_events.end());
        std::string serial_in = s.serial_in + controls.serial_in;
        s = controls;
        s.step_clocks = clocks;
        s.step_cpu = cpu;
        s.step_instr = ins;
        s.step_over = over;
        s.step_out = out;
        s.reset_pressed = rst;
        s.pokes = std::move(pokes);
        s.serial_in = std::move(serial_in);
        s.key_events = std::move(keys);
        controls.serial_in.clear();
        controls.key_events.clear();
        controls.step_clocks = 0;
        controls.step_cpu = controls.step_instr = controls.step_over = controls.step_out = 0;
        controls.reset_pressed = false;
        controls.pokes.clear();
        received.clear();
        received.swap(serial_out_);
        if (picture_serial_ != shown_picture_) {
            shown_picture_ = picture_serial_;
            pic = picture_;
            new_picture = true;
        }
    }

    // Speed meters (twice a second).
    const double since = Seconds(Clock::now() - speed_t0_).count();
    if (since >= 0.5) {
        speed_hz_ = double(snap.cycles - speed_cycles0_) / since;
        cpu_hz_ = double(snap.cpu_cycles - cpu_cycles0_) / since;
        speed_cycles0_ = snap.cycles;
        cpu_cycles0_ = snap.cpu_cycles;
        speed_t0_ = Clock::now();
    }
    snap.speed_hz = speed_hz_;
    snap.cpu_hz = cpu_hz_;
    return new_picture;
}
