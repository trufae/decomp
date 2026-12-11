V ?= v
CC ?= cc
VFLAGS ?= -ownership -prod -cc $(CC)
UIVFLAGS ?= -prod -cc $(CC)
R2 ?= r2
PKG_CONFIG ?= pkg-config
R2_PLUGIN = bin/core_vd.$(shell $(R2) -H R2_LIBEXT)
R2_PLUGIN_DIR = $(shell $(R2) -H R2_USER_PLUGINS)
DECOMP_SOURCES := $(shell find analysis arm64 dataindex debuginfo discover image ir libdata libid lift metadata pipeline project x86 -name '*.v') $(shell find libdata/data libid/data -type f) v.mod debuginfo/dwarf_compression.h ir/prelude.h thirdparty/zydis/Zydis.c thirdparty/zydis/Zydis.h thirdparty/zydis/decomp_adapter.h

.PHONY: all ui radare2 radare2-install radare2-test test check fmt clean quality-test quality-corpus quality platform-test extension-test
all: bin/decomp

bin/decomp: $(DECOMP_SOURCES) $(wildcard cmd/decomp/*.v) docs/usage.txt
	mkdir -p bin
	$(V) $(VFLAGS) -o $@ cmd/decomp

radare2: $(R2_PLUGIN)

build/radare2/core_vd.o: plugins/radare2/core_vd.c plugins/radare2/core_vd.h
	mkdir -p build/radare2
	$(CC) $(CPPFLAGS) $(CFLAGS) $(shell $(PKG_CONFIG) --cflags r_core) -fPIC -c -o $@ $<

$(R2_PLUGIN): $(DECOMP_SOURCES) build/radare2/core_vd.o plugins/radare2/decomp.v
	mkdir -p bin
	$(V) $(VFLAGS) -shared -enable-globals -ldflags "'$(CURDIR)/build/radare2/core_vd.o' $(shell $(PKG_CONFIG) --libs r_core)" -o $@ plugins/radare2

radare2-install: $(R2_PLUGIN)
	install -d "$(DESTDIR)$(R2_PLUGIN_DIR)"
	install -m 755 "$(R2_PLUGIN)" "$(DESTDIR)$(R2_PLUGIN_DIR)/"

radare2-test: $(R2_PLUGIN)
	python3 tests/radare2.py --r2 "$(R2)" --plugin "$(R2_PLUGIN)" --cc "$(CC)"

ui: bin/decomp bin/decomp-ui

bin/decomp-ui: $(wildcard cmd/decomp-ui/*.v cmd/decomp-ui/*.h debugger/*.v) v.mod
	mkdir -p bin
	$(V) $(UIVFLAGS) -o $@ cmd/decomp-ui

check:
	$(V) -ownership -check cmd/decomp
	$(V) fmt -verify analysis arm64 cmd dataindex debuginfo debugger discover image ir libdata libid lift metadata pipeline plugins project x86

fmt:
	$(V) fmt -w analysis arm64 cmd dataindex debuginfo debugger discover image ir libdata libid lift metadata pipeline plugins project x86

test:
	VEXE='$(V)' python3 tests/run.py

platform-test:
	python3 tests/platform_checks.py --v '$(V)' --cc '$(CC)' $(PLATFORM_ARGS)

extension-test:
	python3 -m unittest discover -s tests/extensions -p 'test_*.py' -v

# This harness can be validated even when a host/compiler cannot build Decomp.
quality-test:
	python3 -m unittest discover -s tests/quality -p 'test_*.py' -v

quality-corpus:
	python3 tests/quality/run.py --build-only $(QUALITY_ARGS)

quality: bin/decomp
	python3 tests/quality/run.py --decomp ./bin/decomp $(QUALITY_ARGS)

clean:
	rm -rf bin build
	rm -f thirdparty/zydis/Zydis.o
