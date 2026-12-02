// ============================================================================
// Mirage 64 — browser lab bench (sim/web/main.cpp), compiled to WebAssembly
// ============================================================================
// Same Machine, same panels as the native build. The difference: a browser
// tab must hand control back to the browser after every frame (it's how the
// page stays responsive), so instead of a simulation thread we do:
//
//   every animation frame (~60x/s):
//       simulate up to ~12 ms worth of clock cycles
//       draw the panels
//       return to the browser
//
// Emscripten's SDL2 port turns the SDL window into an HTML <canvas>.
// ============================================================================

#include <SDL.h>
#include <emscripten.h>

#include <algorithm>
#include <chrono>

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"
#include "machine.h"
#include "ui.h"

using Clock = std::chrono::steady_clock;
using Seconds = std::chrono::duration<double>;

struct App {
    SDL_Window* window = nullptr;
    SDL_Renderer* renderer = nullptr;
    SDL_Texture* screen = nullptr;
    int tex_w = 640, tex_h = 480;
    Machine* machine = nullptr;
    Symbols syms;
    UiControls controls;
    UiSnapshot snap;
    Terminal term;
    uint64_t shown_serial = ~0ull;
    uint64_t shown_live_at = ~0ull;
    Clock::time_point last_frame = Clock::now();
    Clock::time_point speed_t0 = Clock::now();
    uint64_t speed_cycles0 = 0, cpu_cycles0 = 0;
};

static void Frame(void* arg) {
    App& a = *static_cast<App*>(arg);
    Machine& m = *a.machine;

    SDL_Event ev;
    while (SDL_PollEvent(&ev)) ImGui_ImplSDL2_ProcessEvent(&ev);

    // ---- Apply the user's controls -----------------------------------------
    m.SetSwitches(uint8_t(a.controls.switches));
    m.Analyzer().enabled = a.controls.la_enabled;
    if (a.controls.reset_pressed) m.Reset();
    a.controls.reset_pressed = false;
    StopEvent stop = ApplyRequests(m, a.controls);   // steps + pokes (one-shots)

    // ---- Simulate a slice of time ------------------------------------------
    auto now = Clock::now();
    double dt = std::min(Seconds(now - a.last_frame).count(), 0.1);
    a.last_frame = now;
    if (a.controls.running) {
        const uint64_t target = a.controls.throttle ? uint64_t(kClockHz * dt) : UINT64_MAX;
        const auto deadline = now + std::chrono::milliseconds(12);
        uint64_t done = 0;
        while (done < target && Clock::now() < deadline) {
            const StopEvent ev = RunMachine(m, a.controls, 4096);
            done += 4096;
            if (ev.kind != StopEvent::None) { stop = ev; break; }
        }
    }
    if (stop.kind != StopEvent::None) {          // breakpoint, watchpoint or step: pause
        a.controls.running = false;
        a.snap.last_stop = stop;
        ++a.snap.stop_serial;
    }

    // ---- Speed meter --------------------------------------------------------
    double since = Seconds(Clock::now() - a.speed_t0).count();
    if (since >= 0.5) {
        a.snap.speed_hz = (m.Cycles() - a.speed_cycles0) / since;
        a.snap.cpu_hz = (m.CpuCycles() - a.cpu_cycles0) / since;
        a.speed_cycles0 = m.Cycles();
        a.cpu_cycles0 = m.CpuCycles();
        a.speed_t0 = Clock::now();
    }
    FillSnapshot(m, a.controls, a.snap, &a.syms);
    a.term.Feed(m.Serial().TakeReceived());

    // ---- Monitor picture: complete frames, or the frame in progress when paused ----
    const bool live = !a.controls.running && a.controls.show_live_frame;
    const bool changed = live ? (a.shown_live_at != m.Cycles()) : (m.Monitor().FrameSerial() != a.shown_serial);
    if (changed) {
        a.shown_serial = live ? ~0ull : m.Monitor().FrameSerial();
        a.shown_live_at = live ? m.Cycles() : ~0ull;
        if (m.Monitor().Width() != a.tex_w || m.Monitor().Height() != a.tex_h) {
            SDL_DestroyTexture(a.screen);
            a.tex_w = m.Monitor().Width();
            a.tex_h = m.Monitor().Height();
            a.screen = SDL_CreateTexture(a.renderer, SDL_PIXELFORMAT_ARGB8888,
                                         SDL_TEXTUREACCESS_STREAMING, a.tex_w, a.tex_h);
        }
        const auto& pixels = live ? m.Monitor().LiveFrame() : m.Monitor().Frame();
        SDL_UpdateTexture(a.screen, nullptr, pixels.data(), a.tex_w * 4);
    }

    // ---- Draw -----------------------------------------------------------------
    ImGui_ImplSDLRenderer2_NewFrame();
    ImGui_ImplSDL2_NewFrame();
    ImGui::NewFrame();
    DrawScreenPanel(ImTextureID(intptr_t(a.screen)), a.tex_w, a.tex_h, a.snap, live, a.term, a.controls);
    DrawBoardPanel(a.controls, a.snap);
    DrawCpuPanel(a.controls, a.snap, &a.syms);
    DrawToolsPanel(a.controls, a.snap, &a.syms);
    ImGui::Render();
    SDL_SetRenderDrawColor(a.renderer, 18, 18, 24, 255);
    SDL_RenderClear(a.renderer);
    ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), a.renderer);
    SDL_RenderPresent(a.renderer);
}

int main(int argc, char** argv) {
    SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER);
    SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "0");

    static App app;
    const int win_w = kWindowW, win_h = kWindowH;
    app.window = SDL_CreateWindow("Mirage 64", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
                                  win_w, win_h, 0);
    app.renderer = SDL_CreateRenderer(app.window, -1, SDL_RENDERER_ACCELERATED);
    app.screen = SDL_CreateTexture(app.renderer, SDL_PIXELFORMAT_ARGB8888,
                                   SDL_TEXTUREACCESS_STREAMING, app.tex_w, app.tex_h);

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGui::GetIO().IniFilename = nullptr;
    ImGui::StyleColorsDark();
    ImGui_ImplSDL2_InitForSDLRenderer(app.window, app.renderer);
    ImGui_ImplSDLRenderer2_Init(app.renderer);
    SetDefaultLayout(float(win_w), float(win_h));

    LoadSymbols(app.syms, "/rom.lbl", "/mirage64.inc");   // files embedded in the page
    app.machine = new Machine(argc, argv);
    app.machine->Reset();

    // Hand the loop to the browser: call Frame() on every animation frame.
    emscripten_set_main_loop_arg(Frame, &app, 0, true);
    return 0;
}
