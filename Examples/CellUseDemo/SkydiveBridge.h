#import "SkydiveAudio.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Fixed app choices only, served by the current paired screenshot loop.
uint64_t skydive_launch_begin(uint32_t target);
int32_t skydive_launch_poll(uint64_t request, bool clear);
bool skydive_launch_available(void);
int32_t skydive_launch_ms(uint64_t request, bool service);

// Writes text to this phone's pasteboard. There is no way to read it back.
uint64_t skydive_paste_begin(const uint8_t *bytes, size_t count);
bool skydive_paste_available(void);
int32_t skydive_paste_poll(uint64_t request, bool clear);
