// ============================================================================
// Mirage 64 — the simulation host (sim/common/sim_host.cpp)
// ============================================================================
#include "sim_host.h"

#include <cstdio>
#include <cstdlib>

#include "fat32.h"
#include "machine.h"

using Seconds = std::chrono::duration<double>;

static constexpr uint64_t kBatch = 8192;      // ~0.33 ms of hardware time per batch

SimHost::SimHost(const Symbols& syms, int argc, char** argv, bool threaded)
    : syms_(syms), argc_(argc), argv_(argv), threaded_(threaded) {
    // Mirage Link: m64 reaches the virtual serial adapter at localhost:6464.
    // --link-port N to change it, --no-link for none.
    int link_port = LinkServer::kDefaultPort;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--no-link") link_port = 0;
        else if (a == "--link-port" && i + 1 < argc) link_port = std::atoi(argv[++i]);
    }
    std::string link_err;
    if (link_port > 0 && !link_.Listen(link_port, &link_err)) std::fprintf(stderr, "Lab bench: Mirage Link off: %s\n", link_err.c_str());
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

void SimHost::TakeAudio(std::vector<int16_t>& out) {
    out.clear();
    std::lock_guard<std::mutex> lock(mtx_);
    out.swap(audio_box_);
}

// What the Mirage 64 sent over serial: to m64 while it's connected (like a real
// serial port, only one program has it), otherwise to the Serial terminal.
std::string SimHost::FromMirage(Machine& m) {
    std::string bytes = m.Serial().TakeReceived();
    if (!bytes.empty() && link_.Deliver(bytes)) bytes.clear();
    return bytes;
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
    link_.Poll(m.Serial(), uint32_t(kClockHz * 0.010));  // m64's bytes (and BREAKs, 10 ms) onto the wire
    const std::string said = FromMirage(m);
    m.TakeAudio(audio_tmp_);                        // the sound from the last batch
    {
        std::lock_guard<std::mutex> lock(mtx_);
        serial_out_ += said;                        // the Mirage 64 said something (to the terminal)
        audio_box_.insert(audio_box_.end(), audio_tmp_.begin(), audio_tmp_.end());
        if (audio_box_.size() > size_t(Machine::kAudioRate) * 2)          // (nobody listening: keep 1 s)
            audio_box_.erase(audio_box_.begin(), audio_box_.end() - Machine::kAudioRate);
        c = controls_;
        controls_.serial_in.clear();
        controls_.key_events.clear();
        controls_.reset_pressed = false;
        controls_.step_clocks = 0;
        controls_.step_cpu = controls_.step_instr = controls_.step_over = controls_.step_out = 0;
        controls_.pokes.clear();
        controls_.sd_requests.clear();
    }
    sd_pending_.insert(sd_pending_.end(), c.sd_requests.begin(), c.sd_requests.end());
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
    SdService(m, !c.running);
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
    work_snap_.sd_present = m.Sd().Present();
    work_snap_.sd_image = m.Sd().Present() ? m.Sd().ImagePath() : last_image_;
    work_snap_.sd_megabytes = m.Sd().Blocks() / 2048;
    work_snap_.sd_reads = m.Sd().reads;
    work_snap_.sd_writes = m.Sd().writes;
    work_snap_.sd_free_kb = sd_free_kb_;
    work_snap_.sd_dir = sd_dir_;
    work_snap_.sd_list = sd_list_;
    work_snap_.sd_message = sd_message_;
    work_snap_.sd_message_serial = sd_message_serial_;
    if (work_snap_.sd_got_serial != sd_got_serial_) {     // (a fetched file: hand it over once)
        work_snap_.sd_got_name = sd_got_name_;
        work_snap_.sd_got_data = sd_got_data_;
        work_snap_.sd_got_serial = sd_got_serial_;
    }

    work_snap_.link_status = link_.Status();
    work_snap_.link_connected = link_.Connected();
    const std::string said_now = FromMirage(m);
    std::lock_guard<std::mutex> lock(mtx_);
    serial_out_ += said_now;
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
        auto sd_requests = s.sd_requests;
        sd_requests.insert(sd_requests.end(), controls.sd_requests.begin(), controls.sd_requests.end());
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
        s.sd_requests = std::move(sd_requests);
        controls.serial_in.clear();
        controls.sd_requests.clear();          // (once: re-sending a "change into ZORK" each frame looped)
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

// ---------------------------------------------------------------------------
// The SD card panel: carry out its requests with the PC-side FAT32 code, on
// the card in the socket — but only while the Mirage 64 isn't using the card
// (no bytes on the SPI wires for a few batches, or the machine is paused).
// The kernel re-reads the card before every operation, so it sees the changes.
// ---------------------------------------------------------------------------
void SimHost::SdService(Machine& m, bool paused) {
    SdCard& card = m.Sd();
    if (card.bytes != sd_last_bytes_) {
        sd_last_bytes_ = card.bytes;
        sd_idle_ = 0;
        return;
    }
    if (sd_idle_ < 1000) ++sd_idle_;
    // Not while the DOS has a file open (LOAD/SAVE copy 512 bytes between blocks:
    // ~16 ms without SPI traffic), nor within ~10 ms of the last byte on the wires.
    if (!paused && (sd_idle_ < 30 || m.Peek(0x9BFA) != 0)) return;
    if (card.Present()) last_image_ = card.ImagePath();

    auto say = [&](const std::string& msg) {
        sd_message_ = msg;
        ++sd_message_serial_;
    };
    auto join = [&](const std::string& name) { return sd_dir_ == "/" ? "/" + name : sd_dir_ + "/" + name; };
    for (SdRequest& r : sd_pending_) {
        SdCardDevice dev(card);
        Fat32 fat(dev);
        const bool mounted = card.Present() && fat.Mount();
        switch (r.kind) {
            case SdRequest::Refresh: break;
            case SdRequest::Eject:
                card.Eject();
                m.SyncCardDetect();
                say("Card ejected");
                break;
            case SdRequest::Insert: {
                const std::string img = r.path.empty() ? last_image_ : r.path;
                if (card.Insert(img)) { say("Card inserted: " + img); sd_dir_ = "/"; }
                else say("Can't open " + img);
                m.SyncCardDetect();
                break;
            }
            case SdRequest::NewCard: {
                const std::string img = r.path.empty() ? (last_image_.empty() ? default_card_ : last_image_) : r.path;
                card.Eject();
                std::string err;
                if (CreateCardImage(img, 64, &err) && card.Insert(img)) { say("A new, empty card: " + img); sd_dir_ = "/"; }
                else say("New card failed: " + err);
                m.SyncCardDetect();
                break;
            }
            case SdRequest::ChangeDir: {
                std::string d = r.path;
                if (d == "..") {
                    const size_t slash = sd_dir_.find_last_of('/');
                    d = slash == 0 ? "/" : sd_dir_.substr(0, slash);
                } else if (!d.empty() && d[0] != '/') {
                    d = join(d);
                }
                sd_dir_ = d.empty() ? "/" : d;
                break;
            }
            case SdRequest::Put:
                if (!mounted) { say("No card"); break; }
                if (fat.WriteFile(join(r.path), r.data))
                    say("Added " + r.path + " (" + std::to_string(r.data.size()) + " bytes) to " + sd_dir_);
                else say(r.path + ": " + fat.Error());
                break;
            case SdRequest::Get:
                if (!mounted) { say("No card"); break; }
                if (fat.ReadFile(join(r.path), sd_got_data_)) {
                    sd_got_name_ = r.path;
                    ++sd_got_serial_;
                } else {
                    say(r.path + ": " + fat.Error());
                }
                break;
            case SdRequest::MakeDir:
                if (!mounted) { say("No card"); break; }
                if (fat.MakeDir(join(r.path))) say("Made the directory " + r.path);
                else say(fat.Error());
                break;
            case SdRequest::Remove:
                if (!mounted) { say("No card"); break; }
                if (fat.Remove(join(r.path))) say("Deleted " + r.path);
                else say(fat.Error());
                break;
        }
        sd_relist_ = true;
    }
    sd_pending_.clear();

    // The listing: after our own changes, and when the 6502 has written to the card.
    if (!sd_relist_ && card.changes == sd_listed_changes_) return;
    sd_relist_ = false;
    sd_listed_changes_ = card.changes;
    sd_list_.clear();
    sd_free_kb_ = 0;
    if (!card.Present()) return;
    SdCardDevice dev(card);
    Fat32 fat(dev);
    std::vector<Fat32::Entry> entries;
    if (!fat.Mount() || !fat.List(sd_dir_, entries)) {
        if (sd_dir_ != "/") { sd_dir_ = "/"; sd_relist_ = true; }
        return;
    }
    for (const auto& e : entries) sd_list_.push_back(SdEntry{e.name, e.size, e.dir});
    sd_free_kb_ = fat.FreeBytes() / 1024;
}
