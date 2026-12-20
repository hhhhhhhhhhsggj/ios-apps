#pragma once
#include "LumoGGUF.h"
#include <stdint.h>
#include <stddef.h>
// Only these declarations cross into Swift. Guest kernel headers stay private.
int lumo_linux_boot(const char * _Nonnull data, const char * _Nonnull exchange);
// Returns negative host errors, or a decoded guest exit code. Merged stdout/stderr.
int lumo_linux_run(uint64_t job, const char * _Nonnull command, int interactive,
                   unsigned timeout_seconds, void (^ _Nonnull output)(const uint8_t * _Nonnull bytes, size_t length));
int lumo_linux_write(uint64_t job, const uint8_t * _Nonnull bytes, size_t length);
void lumo_linux_cancel(uint64_t job);
