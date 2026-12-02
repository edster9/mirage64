// ============================================================================
// Mirage 64 — native lab bench (sim/native/main.cpp)
// ============================================================================
// Two threads:
//
//   SIM THREAD                          GUI THREAD (main)
//   ───────────                         ─────────────────
//   owns the Machine                    owns the window + panels
//   ticks the clock in batches          60x/s: draw panels + monitor picture
//        │                                     │
//        └──── Shared (mutex-protected) ───────┘
//              controls  →  sim     (run/pause, switches, stops, step requests, pokes)
//              snapshot  →  GUI     (registers, memory, history, logic analyzer...)
//              frame     →  GUI     (monitor picture: last complete frame, or the
//                                    frame in progress while paused)
//              serial    ↔  both    (typed bytes → sim; received bytes → terminal)
//
// Why? Drawing the GUI takes time. On one thread, every millisecond spent
// drawing is a millisecond the hardware isn't simulated. With two threads,
// the simulation gets a CPU core to itself.
//
// Headless modes (no window):
//   mirage64 --term [--fast]                 serial console in THIS terminal window
//                                            (like `screen /dev/ttyUSB0 115200` on real hardware)
//   mirage64 --bench [--switches N]          speed test
//   mirage64 --trace N [--switches S]        CPU bus trace (logic analyzer)
//   mirage64 --screenshot out.ppm [--frames N] [--switches N]
//
// Developer option (runs the real GUI, saves the whole window as a picture):
//   SDL_VIDEODRIVER=offscreen mirage64 --ui-shot out.ppm [--ui-frames N]
//        [--ui-tab 0..3] [--ui-break ADDR] [--ui-span N]
//        [--ui-screen 0..1] [--ui-type TEXT] [--ui-type-frame N]   (TEXT: "\n" = Enter)
// ============================================================================

#include <SDL.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"
#include "machine.h"
#include "ui.h"

int RunTerminal(int argc, char** argv, bool fast);   // term_mode.cpp

using Clock = std::chrono::steady_clock;
using Seconds = std::chrono::duration<double>;

// Everything the two threads share. Only touched while holding `mtx`.
struct Shared {
    std::mutex mtx;
    UiControls controls;              // GUI writes, sim reads (sim may set running=false on a stop)
    UiSnapshot snapshot;              // sim writes, GUI reads
    std::vector<uint32_t> frame;      // sim writes, GUI reads
    int frame_w = 640, frame_h = 480;
    uint64_t frame_serial = 0;
    std::string serial_out;           // sim writes (received from the Mirage 64), GUI takes
    std::atomic<bool> quit{false};
};

// --------------------------------------------------------------------------
// The simulation thread: the "hardware" lives here.
// --------------------------------------------------------------------------
static void SimThread(Shared& sh, const Symbols& syms, int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();

    // Throttling: remember a starting point (wall time + cycle count) and
    // never let simulated time get ahead of real time since that point.
    auto anchor_time = Clock::now();
    uint64_t anchor_cycles = m.Cycles();
    uint64_t published_frame = ~0ull;      // monitor frame serial last sent
    uint64_t published_live_at = ~0ull;    // clock count of the last "frame in progress" sent
    auto last_publish = Clock::now();
    StopEvent last_stop;
    uint64_t stop_serial = 0;
    UiSnapshot snap;                       // filled here, then handed over under the lock

    constexpr uint64_t kBatch = 8192;      // ~0.33 ms of hardware time per batch

    while (!sh.quit) {
        // 1. Pick up the user's latest wishes (and consume the one-shot requests).
        UiControls c;
        {
            std::lock_guard<std::mutex> lock(sh.mtx);
            sh.serial_out += m.Serial().TakeReceived();   // the Mirage 64 said something
            c = sh.controls;
            sh.controls.serial_in.clear();
            sh.controls.reset_pressed = false;
            sh.controls.step_clocks = 0;
            sh.controls.step_cpu = sh.controls.step_instr = sh.controls.step_over = sh.controls.step_out = 0;
            sh.controls.pokes.clear();
        }
        m.SetSwitches(uint8_t(c.switches));
        m.Analyzer().enabled = c.la_enabled;
        if (c.reset_pressed) m.Reset();

        // 2. Run the clock (or carry out step requests while paused).
        const bool had_pokes = !c.pokes.empty();
        StopEvent ev = ApplyRequests(m, c);
        const bool acted = ev.kind != StopEvent::None || had_pokes;
        if (c.running) {
            const StopEvent run_ev = RunMachine(m, c, kBatch);
            if (run_ev.kind != StopEvent::None) ev = run_ev;
        } else if (!acted) {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
        const bool stopped = ev.kind != StopEvent::None;
        if (stopped) {
            last_stop = ev;
            ++stop_serial;
        }

        // 3. Throttle: if we're ahead of real time, wait.
        auto now = Clock::now();
        if (c.running && c.throttle && !stopped) {
            double sim_s = (m.Cycles() - anchor_cycles) / kClockHz;
            double wall_s = Seconds(now - anchor_time).count();
            if (sim_s > wall_s) {
                std::this_thread::sleep_for(Seconds(sim_s - wall_s));
            } else if (wall_s - sim_s > 0.1) {
                // Fallen behind real time: don't sprint to "catch up"; restart the clock.
                anchor_time = now;
                anchor_cycles = m.Cycles();
            }
        } else {
            anchor_time = now;
            anchor_cycles = m.Cycles();
        }

        // 4. Publish — at most ~60x/s, but immediately after a stop or a step.
        const bool paused = !c.running || stopped;
        if (!stopped && !acted && Seconds(Clock::now() - last_publish).count() < 0.015) continue;
        last_publish = Clock::now();
        FillSnapshot(m, c, snap, &syms);      // the heavy part, outside the lock
        snap.last_stop = last_stop;
        snap.stop_serial = stop_serial;

        std::lock_guard<std::mutex> lock(sh.mtx);
        if (stopped) sh.controls.running = false;   // a breakpoint/watchpoint/step pauses the machine
        std::swap(sh.snapshot, snap);
        // Monitor picture: completed frames while running; the frame in progress while paused.
        if (paused && c.show_live_frame) {
            if (published_live_at != m.Cycles()) {
                published_live_at = m.Cycles();
                sh.frame = m.Monitor().LiveFrame();
                sh.frame_w = m.Monitor().Width();
                sh.frame_h = m.Monitor().Height();
                ++sh.frame_serial;
            }
        } else if (m.Monitor().FrameSerial() != published_frame) {
            published_frame = m.Monitor().FrameSerial();
            published_live_at = ~0ull;
            sh.frame = m.Monitor().Frame();
            sh.frame_w = m.Monitor().Width();
            sh.frame_h = m.Monitor().Height();
            ++sh.frame_serial;
        }
    }
}

// --------------------------------------------------------------------------
// Command line
// --------------------------------------------------------------------------
static int HandleHeadless(int argc, char** argv, bool* handled) {
    *handled = true;
    std::string shot;
    int frames = 6, switches = 0;
    bool bench = false, term = false, fast = false;
    int trace = 0;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--bench") bench = true;
        else if (a == "--term") term = true;
        else if (a == "--fast") fast = true;
        else if (a == "--trace" && i + 1 < argc) trace = std::stoi(argv[++i]);
        else if (a == "--screenshot" && i + 1 < argc) shot = argv[++i];
        else if (a == "--frames" && i + 1 < argc) frames = std::stoi(argv[++i]);
        else if ((a == "--switches" || a == "--pattern") && i + 1 < argc) switches = std::stoi(argv[++i]);
    }
    if (term) return RunTerminal(argc, argv, fast);
    if (bench) return RunBenchmark(argc, argv, switches);
    if (trace) return RunTrace(argc, argv, trace, switches);
    if (!shot.empty()) return RunScreenshot(argc, argv, shot, frames, switches);
    *handled = false;
    return 0;
}

// Save the renderer's current picture (the whole window) as a PPM file.
static void SaveWindowShot(SDL_Renderer* r, int w, int h, const std::string& path) {
    std::vector<uint32_t> px(size_t(w) * h);
    SDL_RenderReadPixels(r, nullptr, SDL_PIXELFORMAT_ARGB8888, px.data(), w * 4);
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return;
    std::fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (uint32_t p : px) {
        const unsigned char rgb[3] = {uint8_t(p >> 16), uint8_t(p >> 8), uint8_t(p)};
        std::fwrite(rgb, 1, 3, f);
    }
    std::fclose(f);
}

int main(int argc, char** argv) {
    bool handled = false;
    int rc = HandleHeadless(argc, argv, &handled);
    if (handled) return rc;

    std::string ui_shot;
    int ui_frames = 60, ui_tab = -1, ui_span = 0, ui_screen = -1, ui_type_frame = 0;
    long ui_break = -1;
    std::string ui_type;
    for (int i = 1; i + 1 < argc; ++i) {
        std::string a = argv[i];
        if (a == "--ui-shot") ui_shot = argv[++i];
        else if (a == "--ui-frames") ui_frames = std::stoi(argv[++i]);
        else if (a == "--ui-tab") ui_tab = std::stoi(argv[++i]);
        else if (a == "--ui-break") ui_break = std::stol(argv[++i], nullptr, 16);
        else if (a == "--ui-span") ui_span = std::stoi(argv[++i]);
        else if (a == "--ui-screen") ui_screen = std::stoi(argv[++i]);
        else if (a == "--ui-type") ui_type = argv[++i];
        else if (a == "--ui-type-frame") ui_type_frame = std::stoi(argv[++i]);
    }
    // "\n" typed on a shell command line arrives as backslash + n: make it Enter.
    for (size_t p; (p = ui_type.find("\\n")) != std::string::npos;) ui_type.replace(p, 2, "\n");

    // ---- Window + renderer (WSLg shows it as a normal Windows window) ------
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) != 0) {
        std::fprintf(stderr, "SDL_Init failed: %s\n", SDL_GetError());
        return 1;
    }
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0");   // crisp, blocky pixels when scaled
    const int win_w = kWindowW, win_h = kWindowH;
    SDL_Window* window = SDL_CreateWindow("Mirage 64 — lab bench", SDL_WINDOWPOS_CENTERED,
                                          SDL_WINDOWPOS_CENTERED, win_w, win_h,
                                          SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
    SDL_Renderer* renderer =
        SDL_CreateRenderer(window, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!window || !renderer) {
        std::fprintf(stderr, "Window/renderer failed: %s\n", SDL_GetError());
        return 1;
    }

    // The monitor picture lives in a texture we refresh whenever a new frame arrives.
    int tex_w = 640, tex_h = 480;
    SDL_Texture* screen = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                                            SDL_TEXTUREACCESS_STREAMING, tex_w, tex_h);

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGui::GetIO().IniFilename = nullptr;
    ImGui::StyleColorsDark();
    ImGui_ImplSDL2_InitForSDLRenderer(window, renderer);
    ImGui_ImplSDLRenderer2_Init(renderer);
    SetDefaultLayout(float(win_w), float(win_h));

    // Names for the debugger (labels from the linker + hardware registers).
    Symbols syms;
    LoadSymbols(syms, "build/sw/rom.lbl", "sw/include/mirage64.inc");

    // ---- Start the hardware on its own thread -----------------------------
    Shared sh;
    std::thread sim(SimThread, std::ref(sh), std::cref(syms), argc, argv);

    UiControls controls;
    if (ui_break >= 0) controls.stops.breakpoints.push_back(uint16_t(ui_break));
    if (ui_span > 0) controls.la_span = ui_span;
    if (ui_tab >= 0) SelectToolsTab(ui_tab);
    if (ui_screen >= 0) SelectScreenTab(ui_screen);
    Terminal term;
    int frame_count = 0;
    UiSnapshot snap;
    uint64_t shown_serial = 0, seen_stop_serial = 0;
    uint64_t speed_cycles0 = 0, cpu_cycles0 = 0;
    auto speed_t0 = Clock::now();
    double speed_hz = 0, cpu_hz = 0;
    std::vector<uint32_t> frame;

    bool quit = false;
    while (!quit) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            ImGui_ImplSDL2_ProcessEvent(&ev);
            if (ev.type == SDL_QUIT) quit = true;
        }

        // Developer option: "type" the --ui-type text at GUI frame N.
        if (!ui_type.empty() && frame_count == ui_type_frame) controls.serial_in += PasteToSerial(ui_type.c_str());

        // Exchange controls/snapshot with the sim thread.
        int fw = 0, fh = 0;
        bool new_frame = false;
        std::string received;
        {
            std::lock_guard<std::mutex> lock(sh.mtx);
            snap = sh.snapshot;
            // The sim thread paused itself (breakpoint, watchpoint, step): follow it.
            if (snap.stop_serial != seen_stop_serial) {
                seen_stop_serial = snap.stop_serial;
                controls.running = false;
            }
            // Hand over our settings; ADD our one-shot requests to any not yet consumed.
            UiControls& s = sh.controls;
            const uint64_t clocks = s.step_clocks + controls.step_clocks;
            const int cpu = s.step_cpu + controls.step_cpu, ins = s.step_instr + controls.step_instr,
                      over = s.step_over + controls.step_over, out = s.step_out + controls.step_out;
            const bool rst = s.reset_pressed || controls.reset_pressed;
            auto pokes = s.pokes;
            pokes.insert(pokes.end(), controls.pokes.begin(), controls.pokes.end());
            std::string serial_in = s.serial_in + controls.serial_in;
            s = controls;
            s.step_clocks = clocks;
            s.step_cpu = cpu; s.step_instr = ins; s.step_over = over; s.step_out = out;
            s.reset_pressed = rst;
            s.pokes = std::move(pokes);
            s.serial_in = std::move(serial_in);
            controls.serial_in.clear();
            received.swap(sh.serial_out);
            controls.step_clocks = 0;
            controls.step_cpu = controls.step_instr = controls.step_over = controls.step_out = 0;
            controls.reset_pressed = false;
            controls.pokes.clear();

            if (sh.frame_serial != shown_serial) {
                shown_serial = sh.frame_serial;
                frame = sh.frame;
                fw = sh.frame_w;
                fh = sh.frame_h;
                new_frame = true;
            }
        }

        term.Feed(received);

        // Speed meters (twice a second).
        double since = Seconds(Clock::now() - speed_t0).count();
        if (since >= 0.5) {
            speed_hz = (snap.cycles - speed_cycles0) / since;
            cpu_hz = (snap.cpu_cycles - cpu_cycles0) / since;
            speed_cycles0 = snap.cycles;
            cpu_cycles0 = snap.cpu_cycles;
            speed_t0 = Clock::now();
        }
        snap.speed_hz = speed_hz;
        snap.cpu_hz = cpu_hz;

        // New picture from the monitor? Upload it to the texture.
        if (new_frame && !frame.empty()) {
            if (fw != tex_w || fh != tex_h) {
                SDL_DestroyTexture(screen);
                tex_w = fw;
                tex_h = fh;
                screen = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                                           SDL_TEXTUREACCESS_STREAMING, tex_w, tex_h);
            }
            SDL_UpdateTexture(screen, nullptr, frame.data(), tex_w * 4);
        }

        ImGui_ImplSDLRenderer2_NewFrame();
        ImGui_ImplSDL2_NewFrame();
        ImGui::NewFrame();
        DrawScreenPanel(ImTextureID(intptr_t(screen)), tex_w, tex_h, snap,
                        !controls.running && controls.show_live_frame, term, controls);
        DrawBoardPanel(controls, snap);
        DrawCpuPanel(controls, snap, &syms);
        DrawToolsPanel(controls, snap, &syms);
        ImGui::Render();

        SDL_SetRenderDrawColor(renderer, 18, 18, 24, 255);
        SDL_RenderClear(renderer);
        ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), renderer);
        ++frame_count;
        if (!ui_shot.empty() && frame_count >= ui_frames) {
            SaveWindowShot(renderer, win_w, win_h, ui_shot);
            quit = true;
        }
        SDL_RenderPresent(renderer);   // waits for the display refresh (vsync)
        if (!ui_shot.empty()) std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }

    sh.quit = true;
    sim.join();

    ImGui_ImplSDLRenderer2_Shutdown();
    ImGui_ImplSDL2_Shutdown();
    ImGui::DestroyContext();
    SDL_DestroyTexture(screen);
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
    return 0;
}
