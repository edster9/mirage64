// Mirage 64 — WebAssembly-only stubs.
//
// Verilator's runtime asks the OS "which CPU cores may this thread use?" via
// pthread_getaffinity_np(), a Linux-only (GNU "_np" = non-portable) function.
// Emscripten's C library looks Linux-like, so the call gets compiled in, but
// the function doesn't exist in a browser. Our model is single-threaded and
// never needs the answer, so we reply "can't tell" (ENOSYS); Verilator then
// falls back to its default.
#include <errno.h>
#include <pthread.h>
#include <sched.h>

extern "C" int pthread_getaffinity_np(pthread_t, size_t, cpu_set_t*) { return ENOSYS; }

// Same story for the thread-pool code: "pin this thread to a core" and
// "which core am I on?" — meaningless in a browser tab.
extern "C" int pthread_setaffinity_np(pthread_t, size_t, const cpu_set_t*) { return ENOSYS; }
extern "C" int sched_getcpu(void) { return 0; }
