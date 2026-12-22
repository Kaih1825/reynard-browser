#!/usr/bin/env python3
"""Writes no-op C versions of the Glean functions MozillaRustComponents looks up.

Glean is Mozilla's telemetry library. Reynard does not link it, and the prebuilt
components panic when its functions are missing. These stubs record and send nothing.
Usage: glean-stubs.py <glean_sym object file> <contract version> <output.c>
"""
import re
import sys

source, contract_version, output = sys.argv[1], int(sys.argv[2]), sys.argv[3]
data = open(source, "rb").read()
start = data.index(b"ffi_glean_core_rustbuffer_from_bytes")
blob = re.compile(rb"[a-z_]+").match(data, start).group(0).decode()
names = [n for n in re.split(r"(?=uniffi_glean_core_)|(?<!uni)(?=ffi_glean_core_)", blob) if n]
names[-1] = re.sub(r"contract$", "", names[-1])

lines = ["#include <stdint.h>",
         "typedef struct { uint64_t capacity; uint64_t len; uint8_t *data; } Buffer;",
         "#define STUB __attribute__((used, visibility(\"default\")))"]
for name in names:
    if name.endswith("uniffi_contract_version"):
        lines.append(f"STUB uint32_t {name}(void) {{ return {contract_version}; }}")
    elif name.endswith("rustbuffer_from_bytes") or name.endswith("_test_get_value"):
        lines.append(f"STUB Buffer {name}(void) {{ Buffer empty = {{0, 0, 0}}; return empty; }}")
    elif name.endswith("_test_get_num_recorded_errors"):
        lines.append(f"STUB int32_t {name}(void) {{ return 0; }}")
    else:
        # Constructors and clones need a non-zero handle; other callers ignore it.
        lines.append(f"STUB uint64_t {name}(void) {{ return 1; }}")

open(output, "w").write("\n".join(lines) + "\n")
print(f"{len(names)} Glean stubs")
