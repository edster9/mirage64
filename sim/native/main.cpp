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
// Speed check of the real GUI (quits after N seconds, prints the average clock rate):
//   mirage64 --ui-seconds N
//
// Developer option (runs the real GUI, saves the whole window as a picture):
//   SDL_VIDEODRIVER=offscreen mirage64 --ui-shot out.ppm [--ui-frames N]
//        [--ui-tab 0..3] [--ui-break ADDR] [--ui-span N]
//        [--ui-type TEXT] [--ui-type-frame N] [--ui-size WxH] [--ui-scale 1.5]
//        [--ui-focus PANEL] [--ui-schematic 1] [--ui-keys TEXT] [--ui-keys-frame N]   (types on the KEYBOARD: real SDL key
//                                                events into the focused monitor panel)   (TEXT: "\n" = Enter)
// ============================================================================

#include <SDL.h>

#include <atomic>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"
#include "machine.h"
#include "schematic.h"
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
            sh.controls.key_events.clear();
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
    std::string shot, type;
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
        else if (a == "--type" && i + 1 < argc) type = argv[++i];
        else if ((a == "--switches" || a == "--pattern") && i + 1 < argc) switches = std::stoi(argv[++i]);
    }
    if (term) return RunTerminal(argc, argv, fast);
    if (bench) return RunBenchmark(argc, argv, switches);
    if (trace) return RunTrace(argc, argv, trace, switches);
    // "\n" typed on a shell command line arrives as backslash + n: make it Enter.
    for (size_t p; (p = type.find("\\n")) != std::string::npos;) type.replace(p, 2, "\n");
    if (!shot.empty()) return RunScreenshot(argc, argv, shot, frames, switches, type);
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
    int ui_frames = 60, ui_tab = -1, ui_span = 0, ui_type_frame = 0, ui_w = 1600, ui_h = 1000;
    float ui_scale = 1.0f;
    std::string ui_focus;                  // bring this panel to the front (screenshots)
    double ui_seconds = 0;                 // > 0: quit after this long (speed measurements)
    long ui_break = -1;
    std::string ui_type, ui_keys;
    int ui_keys_frame = 0;
    for (int i = 1; i + 1 < argc; ++i) {
        std::string a = argv[i];
        if (a == "--ui-shot") ui_shot = argv[++i];
        else if (a == "--ui-frames") ui_frames = std::stoi(argv[++i]);
        else if (a == "--ui-tab") ui_tab = std::stoi(argv[++i]);
        else if (a == "--ui-break") ui_break = std::stol(argv[++i], nullptr, 16);
        else if (a == "--ui-span") ui_span = std::stoi(argv[++i]);
        else if (a == "--ui-type") ui_type = argv[++i];
        else if (a == "--ui-type-frame") ui_type_frame = std::stoi(argv[++i]);
        else if (a == "--ui-size") std::sscanf(argv[++i], "%dx%d", &ui_w, &ui_h);
        else if (a == "--ui-keys") ui_keys = argv[++i];
        else if (a == "--ui-keys-frame") ui_keys_frame = std::stoi(argv[++i]);
        else if (a == "--ui-scale") ui_scale = std::stof(argv[++i]);
        else if (a == "--ui-seconds") ui_seconds = std::stod(argv[++i]);
        else if (a == "--ui-focus") ui_focus = argv[++i];
        else if (a == "--ui-schematic") SchematicDevFullWindow(std::stoi(argv[++i]) != 0);
    }
    // "\n" typed on a shell command line arrives as backslash + n: make it Enter.
    for (size_t p; (p = ui_type.find("\\n")) != std::string::npos;) ui_type.replace(p, 2, "\n");
    for (size_t p; (p = ui_keys.find("\\n")) != std::string::npos;) ui_keys.replace(p, 2, "\n");
    size_t ui_keys_next = 0;
    const bool dev_shot = !ui_shot.empty();

    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) != 0) {
        std::fprintf(stderr, "SDL_Init failed: %s\n", SDL_GetError());
        return 1;
    }

    // ---- Settings: Dear ImGui's layout file + our own section in it -------------
    // ~/.config/mirage64/layout.ini (per user, outside the project). Screenshots
    // made with --ui-shot use the defaults instead, so they come out the same every time.
    UiControls controls;
    WindowPlacement placement;
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    InitUiStyle();
    InstallSettingsHandler(&controls, &placement);
    static std::string ini_path;
    if (!dev_shot) {
        const char* xdg = std::getenv("XDG_CONFIG_HOME");
        const char* home = std::getenv("HOME");
        const std::string dir = (xdg && *xdg) ? std::string(xdg) + "/mirage64"
                                              : std::string(home ? home : ".") + "/.config/mirage64";
        std::error_code ec;
        std::filesystem::create_directories(dir, ec);
        ini_path = dir + "/layout.ini";
        ImGui::LoadIniSettingsFromDisk(ini_path.c_str());   // fills `controls` and `placement` too
        ImGui::GetIO().IniFilename = ini_path.c_str();      // saved a few seconds after changes, and at exit
    } else {
        ImGui::GetIO().IniFilename = nullptr;
    }

    // ---- Window + renderer (WSLg shows it as a normal Windows window) ------
    // First run: 90% of the screen, interface size guessed from the screen height.
    // After that: wherever (and however big) you left it.
    SDL_Rect usable{0, 0, 1600, 1000};
    SDL_GetDisplayUsableBounds(0, &usable);
    int win_x = SDL_WINDOWPOS_CENTERED, win_y = SDL_WINDOWPOS_CENTERED, win_w, win_h;
    Uint32 win_flags = SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI;
    if (dev_shot) {
        win_w = ui_w;
        win_h = ui_h;
        controls.ui_scale = ui_scale;
    } else if (placement.valid) {
        win_x = placement.x;
        win_y = placement.y;
        win_w = std::min(placement.w, usable.w);
        win_h = std::min(placement.h, usable.h);
        if (placement.maximized) win_flags |= SDL_WINDOW_MAXIMIZED;
    } else {
        win_w = usable.w * 9 / 10;
        win_h = usable.h * 9 / 10;
        controls.ui_scale = SuggestedUiScale(usable.h);
    }
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0");   // crisp, blocky pixels when scaled
    SDL_Window* window = SDL_CreateWindow("Mirage 64 — lab bench", win_x, win_y, win_w, win_h, win_flags);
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

    ImGui_ImplSDL2_InitForSDLRenderer(window, renderer);
    ImGui_ImplSDLRenderer2_Init(renderer);

    // Names for the debugger (labels from the linker + hardware registers).
    Symbols syms;
    LoadSymbols(syms, "build/sw/rom.lbl", "sw/include/mirage64.inc");

    // ---- Start the hardware on its own thread -----------------------------
    Shared sh;
    std::thread sim(SimThread, std::ref(sh), std::cref(syms), argc, argv);

    if (ui_break >= 0) controls.stops.breakpoints.push_back(uint16_t(ui_break));
    if (ui_span > 0) controls.la_span = ui_span;
    if (ui_tab >= 0) SelectToolsTab(ui_tab);
    Terminal term;
    int frame_count = 0;
    UiSnapshot snap;
    uint64_t shown_serial = 0, seen_stop_serial = 0;
    uint64_t speed_cycles0 = 0, cpu_cycles0 = 0;
    auto speed_t0 = Clock::now();
    const auto session_t0 = speed_t0;
    double speed_hz = 0, cpu_hz = 0;
    std::vector<uint32_t> frame;

    bool quit = false;
    while (!quit) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            ImGui_ImplSDL2_ProcessEvent(&ev);
            ForwardKeyEvent(ev, controls);         // monitor panel focused: keys -> the Mirage 64
            if (ev.type == SDL_QUIT) quit = true;
        }
        { SDL_Event none{}; ForwardKeyEvent(none, controls); }   // focus gone: release held keys

        // Developer option: type --ui-keys on the keyboard: focus the monitor panel, then
        // push real SDL key events (one character per frame), as if someone typed.
        if (!ui_keys.empty() && frame_count == ui_keys_frame) FocusMonitorPanel();
        if (!ui_keys.empty() && frame_count > ui_keys_frame + 2 && ui_keys_next < ui_keys.size()) {
            uint8_t code;
            bool shift;
            if (AsciiToKey(ui_keys[ui_keys_next++], code, shift)) {
                auto push = [](int sc, bool down) {
                    SDL_Event e{};
                    e.type = down ? SDL_KEYDOWN : SDL_KEYUP;
                    e.key.keysym.scancode = SDL_Scancode(sc);
                    SDL_PushEvent(&e);
                };
                if (shift) push(SDL_SCANCODE_LSHIFT, true);
                push(code, true);
                push(code, false);
                if (shift) push(SDL_SCANCODE_LSHIFT, false);
            }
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
            auto keys = s.key_events;
            keys.insert(keys.end(), controls.key_events.begin(), controls.key_events.end());
            std::string serial_in = s.serial_in + controls.serial_in;
            s = controls;
            s.step_clocks = clocks;
            s.step_cpu = cpu; s.step_instr = ins; s.step_over = over; s.step_out = out;
            s.reset_pressed = rst;
            s.pokes = std::move(pokes);
            s.serial_in = std::move(serial_in);
            s.key_events = std::move(keys);
            controls.serial_in.clear();
            controls.key_events.clear();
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

        // Remember where the window is (saved with the layout).
        const Uint32 wflags = SDL_GetWindowFlags(window);
        placement.maximized = (wflags & SDL_WINDOW_MAXIMIZED) != 0;
        if (!placement.maximized && !(wflags & SDL_WINDOW_MINIMIZED)) {
            SDL_GetWindowPosition(window, &placement.x, &placement.y);
            SDL_GetWindowSize(window, &placement.w, &placement.h);
            placement.valid = true;
        }

        ApplyUiScale(controls.ui_scale);
        ImGui_ImplSDLRenderer2_NewFrame();
        ImGui_ImplSDL2_NewFrame();
        ImGui::NewFrame();
        DrawMainMenuAndDockspace(controls);
        DrawMonitorPanel(ImTextureID(intptr_t(screen)), tex_w, tex_h, snap,
                         !controls.running && controls.show_live_frame, controls);
        DrawTerminalPanel(snap, term, controls);
        DrawBoardPanel(controls, snap);
        DrawCpuPanel(controls, snap, &syms);
        DrawToolsPanel(controls, snap, &syms);
        DrawSchematicPanel(controls, snap);
        if (!ui_focus.empty() && frame_count == 2) ImGui::SetWindowFocus(ui_focus.c_str());
        ImGui::Render();

        SDL_SetRenderDrawColor(renderer, 18, 18, 24, 255);
        SDL_RenderClear(renderer);
        ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), renderer);
        ++frame_count;
        if (!ui_shot.empty() && frame_count >= ui_frames) {
            int out_w = 0, out_h = 0;
            SDL_GetRendererOutputSize(renderer, &out_w, &out_h);
            SaveWindowShot(renderer, out_w, out_h, ui_shot);
            quit = true;
        }
        if (ui_seconds > 0 && Seconds(Clock::now() - session_t0).count() >= ui_seconds) quit = true;
        SDL_RenderPresent(renderer);   // waits for the display refresh (vsync)
        if (!ui_shot.empty()) std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }

    sh.quit = true;
    sim.join();
    {
        const double secs = Seconds(Clock::now() - session_t0).count();
        std::fprintf(stderr, "Lab bench: %d GUI frames in %.1f s (%.0f fps), master clock averaged %.2f MHz\n",
                     frame_count, secs, frame_count / secs, snap.cycles / secs / 1e6);
    }

    ImGui_ImplSDLRenderer2_Shutdown();
    ImGui_ImplSDL2_Shutdown();
    ImGui::DestroyContext();
    SDL_DestroyTexture(screen);
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
    return 0;
}
