# Builds the example plugins as universal (Apple silicon + Intel) .phaseplugin bundles.
#   make              build every example into build/
#   make install      copy them to ~/Library/Application Support/Phase/Plugins
#   make clean
# Add your own plugin by adding its folder name to PLUGINS (sources: <name>/*.c, *.cpp).
# SRC is the folder plugin folders are in: make SRC=../plugins PLUGINS=phyllotaxis builds the
# instruments that come with Phase.

PLUGINS  ?= wavefolder tines template
SRC      ?= examples
BUILD    ?= build
CC       ?= clang
CXX      ?= clang++
ARCHS    ?= -arch arm64 -arch x86_64
MINOS    ?= -mmacosx-version-min=12.0
CFLAGS   ?= -O2 -Wall -Wextra -Wno-unused-parameter -ffast-math
INSTALL  ?= $(HOME)/Library/Application Support/Phase/Plugins

# Bundle names: wavefolder -> Wavefolder.phaseplugin
cap = $(shell echo $(1) | awk '{ print toupper(substr($$0,1,1)) substr($$0,2) }')
BUNDLES := $(foreach p,$(PLUGINS),$(BUILD)/$(call cap,$(p)).phaseplugin)

all: $(BUNDLES)

$(BUILD)/%.phaseplugin: FORCE
	@name=$*; src=$(SRC)/$$(echo $$name | tr 'A-Z' 'a-z'); \
	mkdir -p "$@/Contents/MacOS"; \
	srcs=$$(ls $$src/*.c $$src/*.cpp 2>/dev/null); \
	echo "  $$name.phaseplugin"; \
	$(CC) $(ARCHS) $(MINOS) $(CFLAGS) -Iinclude -dynamiclib -fvisibility=hidden \
	  -install_name @rpath/$$name -o "$@/Contents/MacOS/$$name" $$srcs || exit 1; \
	printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
	  '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
	  '<plist version="1.0"><dict>' \
	  "<key>CFBundleExecutable</key><string>$$name</string>" \
	  "<key>CFBundleIdentifier</key><string>live.bleep.phase.plugin.$$name</string>" \
	  '<key>CFBundlePackageType</key><string>BNDL</string>' \
	  '</dict></plist>' > "$@/Contents/Info.plist"; \
	codesign --force --sign - "$@" >/dev/null 2>&1 || true

install: all
	@mkdir -p "$(INSTALL)"
	@for b in $(BUNDLES); do rm -rf "$(INSTALL)/$$(basename $$b)"; cp -R "$$b" "$(INSTALL)/"; echo "  installed $$(basename $$b)"; done

clean:
	rm -rf $(BUILD)

FORCE:
.PHONY: all install clean FORCE
