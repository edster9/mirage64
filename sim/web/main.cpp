// ============================================================================
// Mirage 64 — browser version (sim/web/main.cpp), compiled to WebAssembly
// ============================================================================
// Same Machine, same panels as the native build, same SimHost. Two builds:
//
//   mirage64-mt.js   THREADED: the simulator runs in a Web Worker (a browser
//                    thread), the page draws on the main thread. Needs the page
//                    to be "cross-origin isolated" (two HTTP headers, sent by
//                    `make serve`), because the threads share memory.
//   mirage64-st.js   SINGLE-THREADED fallback for any other web server: every
//                    animation frame simulates ~12 ms, then draws.
//
// index.html picks the right one. A browser tab must hand control back after
// every frame, so the GUI loop is a callback (Frame) the browser calls ~60x/s.
// Emscripten's SDL2 port turns the SDL window into the page's <canvas>.
//
// Opens in the Computer view (just the screen); "Lab bench" shows the panels.
// URL options: ?bench (open the lab bench), ?computer (the Computer view).
// ============================================================================

#include <SDL.h>
#include <emscripten.h>
#include <emscripten/html5.h>

#include <cstdio>
#include <memory>
#include <string>
#include <vector>

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"
#include "audio_out.h"
#include "card_setup.h"
#include "machine.h"
#include "schematic.h"
#include "sim_host.h"
#include "ui.h"

#ifdef MIRAGE_THREADS
static constexpr bool kThreaded = true;
#else
static constexpr bool kThreaded = false;
#endif

// ---- The browser side of things (JavaScript, called from C++) ---------------------
// The layout (panel arrangement + our settings) lives in the browser's
// localStorage, the web's equivalent of ~/.config/mirage64/layout.ini.
EM_JS(char*, LoadLayoutJs, (), {
    var s = localStorage.getItem("mirage64.layout");
    return s ? stringToNewUTF8(s) : 0;
});
EM_JS(void, SaveLayoutJs, (const char* s), { localStorage.setItem("mirage64.layout", UTF8ToString(s)); });
// ?bench / ?computer in the page address: 1 = lab bench, 2 = Computer view, 0 = not given.
EM_JS(int, UrlViewJs, (), {
    var q = new URLSearchParams(location.search);
    return q.has("bench") ? 1 : q.has("computer") ? 2 : 0;
});
// File > Open / SD card > Add from PC: the browser's own file chooser; the file comes
// back through mirage_open_file() (purpose 0) or mirage_sd_put() (purpose 1).
EM_JS(void, ChooseFileJs, (int purpose), { Module.mirageChooseFile(purpose); });
// Save program / Save to PC: a download.
EM_JS(void, DownloadJs, (const char* name, const uint8_t* data, int len), {
    var blob = new Blob([HEAPU8.slice(data, data + len)], {type: "application/octet-stream"});
    var a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = UTF8ToString(name);
    a.click();
    setTimeout(function() { URL.revokeObjectURL(a.href); }, 1000);
});
// Paste: the clipboard can only be read asynchronously (the browser may ask permission).
EM_JS(void, PasteJs, (), { Module.miragePaste(); });
EM_JS(void, FullscreenJs, (), {
    if (document.fullscreenElement) document.exitFullscreen();
    else document.documentElement.requestFullscreen();
});

struct App {
    SDL_Window* window = nullptr;
    SDL_Renderer* renderer = nullptr;
    SDL_Texture* screen = nullptr;
    int tex_w = 640, tex_h = 480;
    std::unique_ptr<SimHost> host;
    Symbols syms;
    UiControls controls;
    UiSnapshot snap;
    Picture pic;
    std::string received;
    std::string serial_log;       // everything received (read by the browser test)
    Terminal term;
    WindowPlacement placement;    // (unused in the browser: the page decides the size)
    int canvas_w = 0, canvas_h = 0;
    AudioOut audio;               // the PC's speaker (WebAudio, through SDL)
    std::vector<int16_t> sound;
};
static App* g_app = nullptr;

// ---- Called from JavaScript (index.html) ------------------------------------------------
extern "C" {
EMSCRIPTEN_KEEPALIVE void mirage_open_file(const char* name, const uint8_t* data, int len) {
    OpenProgram(name, std::vector<uint8_t>(data, data + len), g_app->controls);
}
EMSCRIPTEN_KEEPALIVE void mirage_paste(const char* text) { PasteText(text, g_app->controls); }
EMSCRIPTEN_KEEPALIVE void mirage_sd_put(const char* name, const uint8_t* data, int len) {
    SdAddFile(name, std::vector<uint8_t>(data, data + len), g_app->controls);
}
EMSCRIPTEN_KEEPALIVE void mirage_status(const char* text) { UiStatus(text); }
EMSCRIPTEN_KEEPALIVE int mirage_threads() { return kThreaded ? 1 : 0; }
EMSCRIPTEN_KEEPALIVE int mirage_keyboard_captured() { return g_app->controls.keyboard_capture ? 1 : 0; }
EMSCRIPTEN_KEEPALIVE const char* mirage_serial_log() { return g_app->serial_log.c_str(); }
EMSCRIPTEN_KEEPALIVE double mirage_speed_hz() { return g_app->snap.speed_hz; }
EMSCRIPTEN_KEEPALIVE int mirage_computer_view() { return g_app->controls.computer_view ? 1 : 0; }
}

static void Download(const std::string& name, const std::vector<uint8_t>& data) {
    DownloadJs(name.c_str(), data.data(), int(data.size()));
}

static void Frame(void* arg) {
    App& a = *static_cast<App*>(arg);

    SDL_Event ev;
    while (SDL_PollEvent(&ev)) {
        ImGui_ImplSDL2_ProcessEvent(&ev);
        ForwardKeyEvent(ev, a.controls);           // screen focused: keys -> the Mirage 64
    }
    { SDL_Event none{}; ForwardKeyEvent(none, a.controls); }   // focus gone: release held keys

    // The canvas fills the browser window (CSS in index.html): follow its size.
    double css_w = 0, css_h = 0;
    emscripten_get_element_css_size("#canvas", &css_w, &css_h);
    if (int(css_w) != a.canvas_w || int(css_h) != a.canvas_h) {
        a.canvas_w = int(css_w);
        a.canvas_h = int(css_h);
        SDL_SetWindowSize(a.window, a.canvas_w, a.canvas_h);
    }

    // ---- The hardware: its own thread (nothing to do here), or a slice of this frame
    if (!a.host->Threaded()) a.host->Pump(0.012);
    const bool new_picture = a.host->Exchange(a.controls, a.snap, a.pic, a.received);
    a.host->TakeAudio(a.sound);
    a.audio.Feed(a.sound);
    a.audio.Update();
    a.term.Feed(a.received);
    UiSerialReceived(a.received);
    a.serial_log += a.received;
    if (a.serial_log.size() > 65536) a.serial_log.erase(0, a.serial_log.size() - 32768);

    if (new_picture && !a.pic.pixels.empty()) {
        if (a.pic.w != a.tex_w || a.pic.h != a.tex_h) {
            SDL_DestroyTexture(a.screen);
            a.tex_w = a.pic.w;
            a.tex_h = a.pic.h;
            a.screen = SDL_CreateTexture(a.renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STREAMING,
                                         a.tex_w, a.tex_h);
        }
        SDL_UpdateTexture(a.screen, nullptr, a.pic.pixels.data(), a.tex_w * 4);
    }

    // ---- Draw -----------------------------------------------------------------
    ApplyUiScale(a.controls.ui_scale);
    ImGui_ImplSDLRenderer2_NewFrame();
    ImGui_ImplSDL2_NewFrame();
    ImGui::NewFrame();
    DrawUi(ImTextureID(intptr_t(a.screen)), a.tex_w, a.tex_h, a.snap, a.term, a.controls, &a.syms);
    ImGui::Render();
    SDL_SetRenderDrawColor(a.renderer, 18, 18, 24, 255);
    SDL_RenderClear(a.renderer);
    ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), a.renderer);
    SDL_RenderPresent(a.renderer);

    // Dear ImGui says when the layout changed (a few seconds later): store it.
    if (ImGui::GetIO().WantSaveIniSettings) {
        SaveLayoutJs(ImGui::SaveIniSettingsToMemory());
        ImGui::GetIO().WantSaveIniSettings = false;
    }
}

int main(int argc, char** argv) {
    SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER);
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0");

    static App app;
    g_app = &app;
    // Sound: browsers only start audio after the visitor clicks or types (SDL resumes it then).
    std::string audio_err;
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0 || !app.audio.Open(&audio_err))
        std::printf("No sound: %s\n", audio_err.empty() ? SDL_GetError() : audio_err.c_str());
    SetUiAudio(&app.audio);
    app.window = SDL_CreateWindow("Mirage 64", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
                                  1400, 900, SDL_WINDOW_RESIZABLE);
    app.renderer = SDL_CreateRenderer(app.window, -1, SDL_RENDERER_ACCELERATED);
    app.screen = SDL_CreateTexture(app.renderer, SDL_PIXELFORMAT_ARGB8888,
                                   SDL_TEXTUREACCESS_STREAMING, app.tex_w, app.tex_h);

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    InitUiStyle();
    InstallSettingsHandler(&app.controls, &app.placement);
    ImGui::GetIO().IniFilename = nullptr;               // no files in a browser: localStorage instead
    app.controls.computer_view = true;                  // visitors see the computer first
    if (char* saved = LoadLayoutJs()) {
        ImGui::LoadIniSettingsFromMemory(saved);        // (remembers the view you left it in)
        free(saved);
    }
    if (const int view = UrlViewJs()) app.controls.computer_view = (view == 2);
    ImGui_ImplSDL2_InitForSDLRenderer(app.window, app.renderer);
    ImGui_ImplSDLRenderer2_Init(app.renderer);

    UiPlatform platform;
    platform.choose_file = ChooseFileJs;
    platform.save_file = Download;
    platform.paste = PasteJs;
    platform.toggle_fullscreen = FullscreenJs;
    platform.example_dirs = {"/examples"};              // embedded in the page
    SetUiPlatform(platform);

    LoadSymbols(app.syms, "/rom.lbl", "/mirage64.inc");   // files embedded in the page

    // The SD card: an image in the page's memory, made with the examples on every
    // load (the SD card panel: Add from PC / Save to PC). (Kept across visits: later.)
    std::string err;
    static char arg_sd[] = "--sd", arg_card[] = "/sdcard.img";
    static char* args[] = {argv[0], arg_sd, arg_card, nullptr};
    if (!EnsureCard("/sdcard.img", {"/examples"}, 40, &err,
                    {{"/SIDPLAY.PRG", "/apps/sidplay.prg"}, {"/MUSIC/DEMO.SID", "/music/demo.sid"}, {"/MUSIC/DIGI.SID", "/music/digi.sid"},
                     {"/BARS.PRG", "/examples/bars.prg"}, {"/HILLS.PRG", "/examples/hills.prg"},
                     {"/BALLS.PRG", "/examples/balls.prg"},
                     {"/GAMES/PATROL.PRG", "/games/patrol.prg"}, {"/GAMES/CHASE.PRG", "/games/chase.prg"},
                     {"/GAMES/STARLANE.PRG", "/games/starlane.prg"},
                     {"/GBASIC.PRG", "/engine/gbasic.prg"},   // RUN "GBASIC": the graphics BASIC
                     {"/DEMOS/SPIN3D.PRG", "/demos/spin3d.prg"}, {"/DEMOS/MAZE3D.PRG", "/demos/maze3d.prg"}, {"/DEMOS/MAZE3DB.PRG", "/demos/maze3db.prg"}, {"/DEMOS/SPIN3DB.PRG", "/demos/spin3db.prg"}, {"/DEMOS/ARENA.PRG", "/demos/arena.prg"},   // RUN "DEMOS/SPIN3D", "DEMOS/MAZE3D"
                     {"/ZORK.PRG", "/zork/zork.prg"},
                     {"/ZORK/ZORK1.Z3", "/zork/zork1.z3"},
                     {"/ZORK/ZORK2.Z3", "/zork/zork2.z3"},
                     {"/ZORK/ZORK3.Z3", "/zork/zork3.z3"}}))
        std::printf("SD card: %s\n", err.c_str());
    app.host = std::make_unique<SimHost>(app.syms, 3, args, kThreaded);
    app.host->SetDefaultCard("/sdcard.img");
    std::printf("Mirage 64: %s\n", kThreaded ? "simulator on its own thread (Web Worker)"
                                             : "single-threaded (this page isn't cross-origin isolated)");

    // Hand the loop to the browser: call Frame() on every animation frame.
    emscripten_set_main_loop_arg(Frame, &app, 0, true);
    return 0;
}
