// SPDX-License-Identifier: MIT
#ifndef DECOMP_CORE_VD_H
#define DECOMP_CORE_VD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
	void *desc;
	const char *raw_arch;
	uint64_t *entries;
	int entry_count;
	int size;
	uint64_t file_offset;
	uint64_t address;
	uint64_t slide;
	uint64_t raw_base;
	bool raw;
	bool physical;
	bool function_entry;
} VdTarget;

typedef struct r_codemeta_t VdCode;
typedef struct r_lib_struct_t RLibStruct;

extern RLibStruct radare_plugin;

bool vd_read(const VdTarget *target, uint8_t *bytes);
bool vd_matches(const VdTarget *target, const uint8_t *bytes);
void vd_error(const char *message);
VdCode *vd_code_new(const char *text);
void vd_code_add_offset(VdCode *code, int start, int end, uint64_t address);

#endif
