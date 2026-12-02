// Mirage 64 — WebAssembly speed test, run under Node.js (no browser, no window).
//   make web-bench
// Same RunBenchmark() as `mirage64 --bench`, so the numbers compare directly
// with the native build.
#include "machine.h"

int main(int argc, char** argv) { return RunBenchmark(argc, argv, 0); }
