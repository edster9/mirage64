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
//              controls  →  sim     (run/pause, reset, switches, steps)
//              snapshot  →  GUI     (cycles, LED, monitor status)
//              frame     →  GUI     (the latest complete monitor picture)
//
// Why? Drawing the GUI takes time. On one thread, every millisecond spent
// drawing is a millisecond the hardware isn't simulated. With two threads,
// the simulation gets a CPU core to itself.
//
// Headless modes (no window):
//   mirage64 --bench [--switches N]          speed test
//   mirage64 --trace N [--switches S]        CPU bus trace (logic analyzer)
//   mirage64 --screenshot out.ppm [--frames N] [--switches N]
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

using Clock = std::chrono::steady_clock;
using Seconds = std::chrono::duration<double>;

// Everything the two threads share. Only touched while holding `mtx`.
struct Shared {
    std::mutex mtx;
    UiControls controls;              // GUI writes, sim reads
    UiSnapshot snapshot;              // sim writes, GUI reads
    std::vector<uint32_t> frame;      // sim writes, GUI reads
    int frame_w = 640, frame_h = 480;
    uint64_t frame_serial = 0;
    std::atomic<bool> quit{false};
};

// --------------------------------------------------------------------------
// The simulation thread: the "hardware" lives here.
// --------------------------------------------------------------------------
static void SimThread(Shared& sh, const Symbols& syms, int argc, char** argv) {
    Machine m(argc, argv);
    uint64_t break_hits = 0;
    m.Reset();

    // Throttling: remember a starting point (wall time + cycle count) and
    // never let simulated time get ahead of real time since that point.
    auto anchor_time = Clock::now();
    uint64_t anchor_cycles = m.Cycles();
    uint64_t published_serial = ~0ull;

    constexpr uint64_t kBatch = 8192;   // ~0.33 ms of hardware time per batch

    while (!sh.quit) {
        // 1. Pick up the user's latest wishes.
        UiControls c;
        {
            std::lock_guard<std::mutex> lock(sh.mtx);
            c = sh.controls;                       // includes this round's one-shot requests
            sh.controls.step_cycles = 0;           // ... which we now consume
            sh.controls.step_cpu = 0;
            sh.controls.step_instr = 0;
            sh.controls.reset_pressed = false;
        }
        const bool do_reset = c.reset_pressed;
        m.SetSwitches(uint8_t(c.switches));
        if (do_reset) m.Reset();

        // 2. Run the clock.
        if (c.running && c.bp_enabled) {
            if (m.RunUntilBreak(kBatch, c.bp_addr)) {
                // Breakpoint! Pause right here, in this thread, before running on.
                ++break_hits;
                std::lock_guard<std::mutex> lock(sh.mtx);
                sh.controls.running = false;
            }
        } else if (c.running) {
            m.Run(kBatch);
        } else if (c.step_cycles || c.step_cpu || c.step_instr) {
            RunStepRequests(m, c.step_cycles, c.step_cpu, c.step_instr);
        } else {
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }

        // 3. Throttle: if we're ahead of real time, wait.
        auto now = Clock::now();
        if (c.running && c.throttle) {
            double sim_s = (m.Cycles() - anchor_cycles) / kClockHz;
            double wall_s = Seconds(now - anchor_time).count();
            if (sim_s > wall_s) {
                std::this_thread::sleep_for(Seconds(sim_s - wall_s));
            } else if (wall_s - sim_s > 0.1) {
                // We've fallen behind real time (the simulator is slower than
                // the hardware). Don't sprint to "catch up"; just restart the clock.
                anchor_time = now;
                anchor_cycles = m.Cycles();
            }
        } else {
            anchor_time = now;
            anchor_cycles = m.Cycles();
        }

        // 4. Publish what the GUI needs.
        std::lock_guard<std::mutex> lock(sh.mtx);
        FillSnapshot(m, c.mem_addr, sh.snapshot, &syms);
        sh.snapshot.break_hits = break_hits;
        if (m.Monitor().FrameSerial() != published_serial) {
            published_serial = m.Monitor().FrameSerial();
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
    bool bench = false;
    int trace = 0;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--bench") bench = true;
        else if (a == "--trace" && i + 1 < argc) trace = std::stoi(argv[++i]);
        else if (a == "--screenshot" && i + 1 < argc) shot = argv[++i];
        else if (a == "--frames" && i + 1 < argc) frames = std::stoi(argv[++i]);
        else if ((a == "--switches" || a == "--pattern") && i + 1 < argc) switches = std::stoi(argv[++i]);
    }
    if (bench) return RunBenchmark(argc, argv, switches);
    if (trace) return RunTrace(argc, argv, trace, switches);
    if (!shot.empty()) return RunScreenshot(argc, argv, shot, frames, switches);
    *handled = false;
    return 0;
}

int main(int argc, char** argv) {
    bool handled = false;
    int rc = HandleHeadless(argc, argv, &handled);
    if (handled) return rc;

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

    // ---- Start the hardware on its own thread -----------------------------
    // Names for the debugger (labels from the linker + hardware registers).
    Symbols syms;
    LoadSymbols(syms, "build/sw/rom.lbl", "sw/include/mirage64.inc");

    Shared sh;
    std::thread sim(SimThread, std::ref(sh), std::cref(syms), argc, argv);
    uint64_t seen_break_hits = 0;

    UiControls controls;
    UiSnapshot snap;
    uint64_t shown_serial = 0;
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

        // Exchange controls/snapshot with the sim thread.
        int fw = 0, fh = 0;
        bool new_frame = false;
        {
            std::lock_guard<std::mutex> lock(sh.mtx);
            snap = sh.snapshot;
            // The sim thread paused itself at a breakpoint: reflect that in our controls.
            if (snap.break_hits != seen_break_hits) {
                seen_break_hits = snap.break_hits;
                controls.running = false;
            }
            // Keep "one-shot" requests the sim hasn't picked up yet.
            controls.step_cycles += sh.controls.step_cycles;
            controls.step_cpu += sh.controls.step_cpu;
            controls.step_instr += sh.controls.step_instr;
            controls.reset_pressed |= sh.controls.reset_pressed;
            sh.controls = controls;
            controls.step_cycles = 0;
            controls.step_cpu = 0;
            controls.step_instr = 0;
            controls.reset_pressed = false;
            if (sh.frame_serial != shown_serial) {
                shown_serial = sh.frame_serial;
                frame.swap(sh.frame);
                fw = sh.frame_w;
                fh = sh.frame_h;
                new_frame = true;
            }
        }

        // Speed meter (twice a second).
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
        DrawMonitorPanel(ImTextureID(intptr_t(screen)), tex_w, tex_h, snap.monitor);
        DrawBoardPanel(controls, snap);
        DrawCpuPanel(controls, snap, &syms);
        DrawMemoryPanel(controls, snap);
        ImGui::Render();

        SDL_SetRenderDrawColor(renderer, 18, 18, 24, 255);
        SDL_RenderClear(renderer);
        ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), renderer);
        SDL_RenderPresent(renderer);   // waits for the display refresh (vsync)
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
