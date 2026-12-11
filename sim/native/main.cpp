// ============================================================================
// Mirage 64 — native lab bench (sim/native/main.cpp)
// ============================================================================
// Two threads (see sim_host.h): the simulation runs on its own thread, the
// window and panels on this one, so drawing never steals time from the hardware.
//
// Headless modes (no window):
//   mirage64 --term [--fast]                 serial console in THIS terminal window
//                                            (like `screen /dev/ttyUSB0 115200` on real hardware)
//   mirage64 --serve [--sd CARD.img]         no window, no keyboard: a Mirage 64 for m64 to talk to
//   mirage64 --bench [--switches N]          speed test
//   mirage64 --trace N [--switches S]        CPU bus trace (logic analyzer)
//   mirage64 --screenshot out.ppm [--frames N] [--switches N]
//   mirage64 --wav out.wav [--seconds N] [--type TEXT] [--sd CARD.img]
//                                            record the sound, exactly (simulated time)
//
// Speed check of the real GUI (quits after N seconds, prints the average clock rate):
//   mirage64 --ui-seconds N
//
// The SD card: the lab bench's own (~/.local/share/mirage64/sdcard.img, made on
// the first run), or --sd CARD.img, or --no-sd (an empty socket).
//
// Mirage Link: m64 reaches the virtual serial adapter at localhost:6464
// (--link-port N to change it, --no-link for none). See link_server.h.
//
// Developer option (runs the real GUI, saves the whole window as a picture):
//   SDL_VIDEODRIVER=offscreen mirage64 --ui-shot out.ppm [--ui-frames N]
//        [--ui-tab 0..3] [--ui-break ADDR] [--ui-span N]
//        [--ui-type TEXT] [--ui-type-frame N] [--ui-size WxH] [--ui-scale 1.5]
//        [--ui-sd-cd FOLDER] [--ui-computer 0|1] [--ui-open FILE] [--ui-la 0|1] [--ui-nodraw 1] [--ui-focus PANEL] [--ui-schematic 1] [--ui-keys TEXT] [--ui-keys-frame N]   (types on the KEYBOARD: real SDL key
//                                                events into the focused monitor panel)   (TEXT: "\n" = Enter)
// ============================================================================

#define SDL_MAIN_HANDLED   // (our own main(); on Windows SDL would otherwise rename it)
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
#include "audio_out.h"
#include "build_profile.h"
#include "machine.h"
#include "card_setup.h"
#include "schematic.h"
#include "sim_host.h"
#include "ui.h"

int RunTerminal(int argc, char** argv, bool fast, bool serve);   // term_mode.cpp

using Clock = std::chrono::steady_clock;
using Seconds = std::chrono::duration<double>;

// --------------------------------------------------------------------------
// Command line
// --------------------------------------------------------------------------
static int HandleHeadless(int argc, char** argv, bool* handled) {
    *handled = true;
    std::string shot, type, wav;
    double seconds = 10;
    int frames = 6, switches = 0;
    bool bench = false, term = false, fast = false, serve = false;
    int trace = 0;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--bench") bench = true;
        else if (a == "--term") term = true;
        else if (a == "--serve") serve = true;
        else if (a == "--fast") fast = true;
        else if (a == "--trace" && i + 1 < argc) trace = std::stoi(argv[++i]);
        else if (a == "--screenshot" && i + 1 < argc) shot = argv[++i];
        else if (a == "--wav" && i + 1 < argc) wav = argv[++i];
        else if (a == "--seconds" && i + 1 < argc) seconds = std::stod(argv[++i]);
        else if (a == "--frames" && i + 1 < argc) frames = std::stoi(argv[++i]);
        else if (a == "--type" && i + 1 < argc) type = argv[++i];
        else if ((a == "--switches" || a == "--pattern") && i + 1 < argc) switches = std::stoi(argv[++i]);
    }
    if (term || serve) return RunTerminal(argc, argv, fast, serve);
    if (bench) return RunBenchmark(argc, argv, switches);
    if (trace) return RunTrace(argc, argv, trace, switches);
    // "\n" typed on a shell command line arrives as backslash + n: make it Enter.
    for (size_t p; (p = type.find("\\n")) != std::string::npos;) type.replace(p, 2, "\n");
    if (!shot.empty()) return RunScreenshot(argc, argv, shot, frames, switches, type);
    if (!wav.empty()) return RunWav(argc, argv, wav, seconds, type);
    *handled = false;
    return 0;
}

static SDL_Window* g_window = nullptr;
static void ToggleFullscreen() {
    const bool full = SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN_DESKTOP;
    SDL_SetWindowFullscreen(g_window, full ? 0 : SDL_WINDOW_FULLSCREEN_DESKTOP);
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
    SDL_SetMainReady();
    bool handled = false;
    int rc = HandleHeadless(argc, argv, &handled);
    if (handled) return rc;

    std::string ui_shot;
    int ui_frames = 60, ui_tab = -1, ui_span = 0, ui_type_frame = 0, ui_w = 1600, ui_h = 1000;
    float ui_scale = 1.0f;
    std::string ui_focus;                  // bring this panel to the front (screenshots)
    int ui_computer = -1;                  // 1/0: start in the Computer view / lab bench
    int ui_la = -1;                        // 0/1: logic analyzer recording off/on (speed A/B tests)
    bool ui_nodraw = false;                // speed A/B tests: exchange with the sim thread, draw nothing
    std::string ui_open;                   // open this program file at frame --ui-type-frame
    std::string ui_sd_cd;                  // the SD card panel: change into this folder (like a double-click)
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
        else if (a == "--ui-computer") ui_computer = std::stoi(argv[++i]);
        else if (a == "--ui-la") ui_la = std::stoi(argv[++i]);
        else if (a == "--ui-nodraw") ui_nodraw = std::stoi(argv[++i]) != 0;
        else if (a == "--ui-open") ui_open = argv[++i];
        else if (a == "--ui-sd-cd") ui_sd_cd = argv[++i];
        else if (a == "--ui-schematic") SchematicDevFullWindow(std::stoi(argv[++i]) != 0);
        else if (a == "--ui-tools") ToolsDevFullWindow(std::stoi(argv[++i]) != 0);
    }
    // "\n" typed on a shell command line arrives as backslash + n: make it Enter.
    for (size_t p; (p = ui_type.find("\\n")) != std::string::npos;) ui_type.replace(p, 2, "\n");
    for (size_t p; (p = ui_keys.find("\\n")) != std::string::npos;) ui_keys.replace(p, 2, "\n");
    size_t ui_keys_next = 0;
    const bool dev_shot = !ui_shot.empty();

    // ---- Draw with the graphics card under WSL --------------------------------
    // WSLg can hand OpenGL to Windows' DirectX (Mesa's "d3d12" driver), but Mesa
    // may pick software drawing (llvmpipe) instead. Drawing the window in software
    // takes CPU time and memory bandwidth from the simulation thread: measured
    // 6.2 -> 10.1 MHz for the lab bench with the GPU drawing. So, under WSL, ask for
    // d3d12 unless you chose a driver yourself (GALLIUM_DRIVER=llvmpipe: software).
#ifndef _WIN32
    if (std::getenv("WSL_DISTRO_NAME") && !std::getenv("GALLIUM_DRIVER") &&
        std::filesystem::exists("/usr/lib/wsl/lib/libd3d12.so"))
        setenv("GALLIUM_DRIVER", "d3d12", 0);
#endif

    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) != 0) {
        std::fprintf(stderr, "SDL_Init failed: %s\n", SDL_GetError());
        return 1;
    }
    // The PC's speaker for the sound chip (no sound is no reason not to run; --no-sound: none).
    AudioOut audio;
    bool want_sound = true;                    // (screenshots: SDL_AUDIODRIVER=dummy keeps them quiet)
    for (int i = 1; i < argc; ++i)
        if (std::string(argv[i]) == "--no-sound") want_sound = false;
    if (want_sound) {
        std::string err;
        if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0 || !audio.Open(&err))
            std::fprintf(stderr, "Lab bench: no sound (%s)\n", err.empty() ? SDL_GetError() : err.c_str());
    }
    SetUiAudio(&audio);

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
#ifdef _WIN32
        const char* xdg = std::getenv("APPDATA");         // Windows: %APPDATA%\mirage64\layout.ini
        const char* home = nullptr;
#else
        const char* xdg = std::getenv("XDG_CONFIG_HOME");
        const char* home = std::getenv("HOME");
#endif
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
        // Only where you can see it: if the saved spot isn't on any screen (a monitor
        // unplugged, the screen layout changed), its title bar would be out of reach.
        // Then: centered on the main screen.
        bool on_screen = false;
        for (int d = 0; d < SDL_GetNumVideoDisplays(); ++d) {
            SDL_Rect b{};
            if (SDL_GetDisplayUsableBounds(d, &b) != 0) continue;
            const SDL_Point title{win_x + std::min(win_w, 200) / 2, win_y + 10};   // a bit of its title bar
            if (SDL_PointInRect(&title, &b)) on_screen = true;
        }
        if (!on_screen) win_x = win_y = SDL_WINDOWPOS_CENTERED;
    } else {
        win_w = usable.w * 9 / 10;
        win_h = usable.h * 9 / 10;
        controls.ui_scale = SuggestedUiScale(usable.h);
    }
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0");   // crisp, blocky pixels when scaled
    const std::string title = std::string("Mirage 64 — lab bench") +
                              (build::kFull ? "" : "  (left out: " + build::LeftOut() + ")");
    SDL_Window* window = SDL_CreateWindow(title.c_str(), win_x, win_y, win_w, win_h, win_flags);
    SDL_Renderer* renderer =
        SDL_CreateRenderer(window, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!window || !renderer) {
        std::fprintf(stderr, "Window/renderer failed: %s\n", SDL_GetError());
        return 1;
    }

    {
        SDL_RendererInfo info{};
        SDL_GetRendererInfo(renderer, &info);
        const char* gallium = std::getenv("GALLIUM_DRIVER");
        std::fprintf(stderr, "Lab bench: drawing with SDL %s%s%s\n", info.name,
                     gallium ? ", Mesa driver " : "", gallium ? gallium : "");
    }

    // The monitor picture lives in a texture we refresh whenever a new frame arrives.
    int tex_w = 640, tex_h = 480;
    SDL_Texture* screen = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                                            SDL_TEXTUREACCESS_STREAMING, tex_w, tex_h);

    g_window = window;
    UiPlatform platform;
    platform.toggle_fullscreen = ToggleFullscreen;
    platform.example_dirs = {"sw/examples", "build/examples"};
    SetUiPlatform(platform);
    ImGui_ImplSDL2_InitForSDLRenderer(window, renderer);
    ImGui_ImplSDLRenderer2_Init(renderer);

    // Names for the debugger (labels from the linker + hardware registers).
    Symbols syms;
    LoadSymbols(syms, "build/sw/rom.lbl", "sw/include/mirage64.inc");

    // ---- The SD card: --sd FILE, --no-sd, or the lab bench's own card ------
    // (~/.local/share/mirage64/sdcard.img; made on the first run, with the examples)
    std::vector<std::string> args(argv, argv + argc);
    bool card_given = false;
    for (const std::string& a : args) card_given |= (a == "--sd" || a == "--no-sd");
    const std::string card = DefaultCardPath();
    if (!card_given && !dev_shot) {
        std::string err;
        if (EnsureCard(card, {"sw/examples", "build/examples"}, 64, &err,
                       {{"/SIDPLAY.PRG", "build/apps/sidplay.prg"}, {"/MUSIC/DEMO.SID", "build/music/demo.sid"}, {"/MUSIC/DIGI.SID", "build/music/digi.sid"},
                        {"/BARS.PRG", "build/examples/bars.prg"}, {"/HILLS.PRG", "build/examples/hills.prg"},
                        {"/BALLS.PRG", "build/examples/balls.prg"},
                        {"/GAMES/PATROL.PRG", "build/games/patrol.prg"}, {"/GAMES/CHASE.PRG", "build/games/chase.prg"},
                        {"/GAMES/STARLANE.PRG", "build/games/starlane.prg"},
                        {"/GBASIC.PRG", "build/engine/gbasic.prg"},   // RUN "GBASIC": the graphics BASIC
                        {"/DEMOS/SPIN3D.PRG", "build/demos/spin3d.prg"}, {"/DEMOS/MAZE3D.PRG", "build/demos/maze3d.prg"}, {"/DEMOS/MAZE3DB.PRG", "build/demos/maze3db.prg"}, {"/DEMOS/SPIN3DB.PRG", "build/demos/spin3db.prg"}, {"/DEMOS/ARENA.PRG", "build/demos/arena.prg"},   // RUN "DEMOS/SPIN3D", "DEMOS/MAZE3D"
                        {"/ZORK.PRG", "build/zmachine/zork.prg"},          // Phase 11: RUN "ZORK"
                        {"/ZORK/ZORK1.Z3", "third_party/zork/zork1.z3"},
                        {"/ZORK/ZORK2.Z3", "third_party/zork/zork2.z3"},
                        {"/ZORK/ZORK3.Z3", "third_party/zork/zork3.z3"}})) {
            args.push_back("--sd");
            args.push_back(card);
        } else {
            std::fprintf(stderr, "SD card: %s\n", err.c_str());
        }
    }
    std::vector<char*> arg_ptrs;
    for (std::string& a : args) arg_ptrs.push_back(a.data());
    arg_ptrs.push_back(nullptr);

    // ---- Start the hardware on its own thread -----------------------------
    SimHost host(syms, int(args.size()), arg_ptrs.data(), /*threaded=*/true);
    host.SetDefaultCard(card);

    if (ui_computer >= 0) controls.computer_view = ui_computer != 0;
    if (ui_la >= 0) controls.la_enabled = ui_la != 0;
    if (ui_break >= 0) controls.stops.breakpoints.push_back(uint16_t(ui_break));
    if (ui_span > 0) controls.la_span = ui_span;
    if (ui_tab >= 0) { SelectToolsTab(ui_tab); controls.show_tools = true; }
    Terminal term;
    int frame_count = 0;
    UiSnapshot snap;
    Picture pic;
    std::string received;
    std::vector<int16_t> sound;
    const auto session_t0 = Clock::now();

    bool quit = false;
    while (!quit) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            ImGui_ImplSDL2_ProcessEvent(&ev);
            if (ev.type == SDL_KEYDOWN && ev.key.keysym.scancode == SDL_SCANCODE_F11 && !ev.key.repeat) {
                ToggleFullscreen();                // F11: full screen (any view)
                continue;
            }
            ForwardKeyEvent(ev, controls);         // monitor focused: keys -> the Mirage 64
            if (ev.type == SDL_DROPFILE) {         // a file dropped on the window
                std::vector<uint8_t> bytes;
                if (FILE* f = std::fopen(ev.drop.file, "rb")) {
                    int ch;
                    while ((ch = std::fgetc(f)) != EOF) bytes.push_back(uint8_t(ch));
                    std::fclose(f);
                    OpenProgram(ev.drop.file, bytes, controls);
                }
                SDL_free(ev.drop.file);
            }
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
        if (!ui_sd_cd.empty() && frame_count == ui_type_frame) {
            SdRequest r;
            r.kind = SdRequest::ChangeDir;
            r.path = ui_sd_cd;
            controls.sd_requests.push_back(std::move(r));
        }
        if (!ui_open.empty() && frame_count == ui_type_frame) {
            std::vector<uint8_t> bytes;
            if (FILE* f = std::fopen(ui_open.c_str(), "rb")) {
                int ch;
                while ((ch = std::fgetc(f)) != EOF) bytes.push_back(uint8_t(ch));
                std::fclose(f);
            }
            OpenProgram(ui_open, bytes, controls);
        }

        // Exchange controls/snapshot/picture with the sim thread.
        const bool new_frame = host.Exchange(controls, snap, pic, received);
        host.TakeAudio(sound);                  // the audio pins' samples -> the PC's speaker
        audio.Feed(sound);
        audio.Update();
        term.Feed(received);
        UiSerialReceived(received);            // (File > Save program listens here)

        // New picture from the monitor? Upload it to the texture.
        if (new_frame && !pic.pixels.empty()) {
            if (pic.w != tex_w || pic.h != tex_h) {
                SDL_DestroyTexture(screen);
                tex_w = pic.w;
                tex_h = pic.h;
                screen = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                                           SDL_TEXTUREACCESS_STREAMING, tex_w, tex_h);
            }
            SDL_UpdateTexture(screen, nullptr, pic.pixels.data(), tex_w * 4);
        }

        // Remember where the window is (saved with the layout).
        const Uint32 wflags = SDL_GetWindowFlags(window);
        placement.maximized = (wflags & SDL_WINDOW_MAXIMIZED) != 0;
        if (!placement.maximized && !(wflags & SDL_WINDOW_MINIMIZED)) {
            SDL_GetWindowPosition(window, &placement.x, &placement.y);
            SDL_GetWindowSize(window, &placement.w, &placement.h);
            placement.valid = true;
        }

        if (ui_nodraw) {                       // (speed A/B test: the GUI thread idles)
            ++frame_count;
            if (ui_seconds > 0 && Seconds(Clock::now() - session_t0).count() >= ui_seconds) quit = true;
            std::this_thread::sleep_for(std::chrono::milliseconds(16));
            continue;
        }
        ApplyUiScale(controls.ui_scale);
        ImGui_ImplSDLRenderer2_NewFrame();
        ImGui_ImplSDL2_NewFrame();
        ImGui::NewFrame();
        DrawUi(ImTextureID(intptr_t(screen)), tex_w, tex_h, snap, term, controls, &syms);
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
