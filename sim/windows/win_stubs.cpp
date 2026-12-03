// Mirage 64 — Windows-only stubs (sim/windows/win_stubs.cpp)
//
// Verilator's runtime asks for sc_time_stamp(), a legacy "what time is it?" hook.
// On Linux the runtime brings a default as a WEAK function (used unless the
// program defines its own); Windows' linker has no weak functions, so the
// Windows build supplies it. We keep time in the Machine, not here.
double sc_time_stamp() { return 0; }
