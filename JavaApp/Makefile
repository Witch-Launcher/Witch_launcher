# Prerequisite variables
SOURCEDIR := src
OUTPUTDIR := build
# JavaApp can be built directly as well as via the repository Makefile.  Do
# not assume its caller supplied BOOTJDK: that made the empty value expand to
# `/javac` in both local builds and CI.  Prefer an explicit BOOTJDK, then the
# active JAVA_HOME, then macOS's registered JDK 8, and finally javac on PATH.
BOOTJDK ?= $(shell if [ -n "$$JAVA_HOME" ] && [ -x "$$JAVA_HOME/bin/javac" ]; then printf '%s/bin' "$$JAVA_HOME"; elif [ -x /usr/libexec/java_home ]; then /usr/libexec/java_home -v 1.8 2>/dev/null | awk '{print $$0 "/bin"}'; else which javac 2>/dev/null | xargs dirname; fi)
ifeq (,$(shell test -x "$(BOOTJDK)/javac" && test -x "$(BOOTJDK)/jar" && echo ok))
$(error JDK 8 was not found. Set BOOTJDK=/path/to/jdk8/bin (or JAVA_HOME=/path/to/jdk8))
endif
# javac/mktemp defaults to /var/folders on the system volume; on a nearly-full
# boot drive that fails with "No space left on device". Keep staging on the
# project volume instead (see root Makefile java -j2 note).
# NOTE: JDK 8 on macOS ignores the TMPDIR env var for its own java.io.tmpdir,
# so -J-Djava.io.tmpdir must be passed explicitly, otherwise the javac JVM's
# own temp files (native library extraction etc.) still land on the boot
# volume and fail with "could not create parent directories" when it is full.
JAVAC_TMPDIR := $(abspath $(OUTPUTDIR)/.javac-tmp)
export TMPDIR := $(JAVAC_TMPDIR)

$(shell mkdir -p $(JAVAC_TMPDIR))

SOURCES := $(shell find $(SOURCEDIR) -type f -name '*.java')
# The SPV overlay is generated against LWJGL 3.4.1 and must be compiled
# against the 3.4.1 core jar only: libs/lwjgl41/lwjgl-system.jar is a stale
# copy of org.lwjgl.system whose Configuration lacks the 3.4.1 fields, and
# the generic classpath below would pick it before lwjgl.jar.
SPV_SOURCE := $(SOURCEDIR)/lwjgl/org/lwjgl/util/shaderc/SPV.java
SPV_CLASS := $(OUTPUTDIR)/lwjgl/org/lwjgl/util/shaderc/SPV.class
SOURCES := $(filter-out $(SPV_SOURCE),$(SOURCES))
CLASSES := $(SOURCES:$(SOURCEDIR)/%.java=$(OUTPUTDIR)/%.class)

# Named JAR_TARGETS, not TARGETS: command-line assignments propagate into
# sub-makes via MAKEFLAGS, and a caller passing TARGETS=... would otherwise
# override this list and break `all` ("No rule to make target 'package'").
JAR_TARGETS := $(shell find $(SOURCEDIR) -mindepth 1 -maxdepth 1 -type d ! -name agent)
JAR_TARGETS := $(JAR_TARGETS:$(SOURCEDIR)/%=$(OUTPUTDIR)/%.jar)
JAR_TARGETS += $(OUTPUTDIR)/lwjgl-3.3.3.jar $(OUTPUTDIR)/lwjgl-3.3.6.jar $(OUTPUTDIR)/lwjgl-3.4.1.jar $(OUTPUTDIR)/cacio-init-agent.jar
JAR_TARGETS += $(OUTPUTDIR)/fsr3-agent.jar

# Add all jars to classpath and allow compiling with private API
JCFLAGS := -J-Djava.io.tmpdir=$(JAVAC_TMPDIR) -cp "$(subst $() $(),:,$(wildcard $(SOURCEDIR)/*/):$(wildcard libs/*/*.jar))" -XDignore.symbol.file

all: $(JAR_TARGETS)
	
# Sometimes the CI produces empty class file resulting in broken jar, so we check and abort here
check_empty_classes:
	@set -e
	@echo "Checking for empty class files"
	$(eval EMPTY_CLASSES := $(shell find $(OUTPUTDIR) -name '*.class' -size 0 | grep -v '\$$' || true))
	@if [ -n "$(EMPTY_CLASSES)" ]; then \
		echo "Error: found empty class files: $(EMPTY_CLASSES)"; \
		exit 1; \
	fi

# Rules for building java class
$(CLASSES): $(OUTPUTDIR)/%.class: $(SOURCEDIR)/%.java
	@set -e; \
	src="$<"; \
	out="$(dir $@)"; \
	base="$$(basename "$$src" .java)"; \
	echo "Compiling $$src"; \
	mkdir -p "$$out"; \
	find "$$out" -maxdepth 1 \( -name "$$base.class" -o -name "$$base\$$*.class" \) -delete; \
	staging="$$(mktemp -d)"; \
	trap 'rm -rf "$$staging"' EXIT; \
	"$(BOOTJDK)/javac" $(JCFLAGS) -d "$$staging" "$$src"; \
	count=$$(find "$$staging" \( -name "$$base.class" -o -name "$$base\$$*.class" \) | wc -l | tr -d ' '); \
	if [ "$$count" -eq 0 ]; then \
		echo "Error: javac produced no class files for $$src"; \
		exit 1; \
	fi; \
	find "$$staging" \( -name "$$base.class" -o -name "$$base\$$*.class" \) -exec cp {} "$$out" \;

# SPV overlay: LWJGL 3.4.1 classes only (see SPV_SOURCE above).
$(SPV_CLASS): $(SPV_SOURCE) $(OUTPUTDIR)/lwjgl/org/jspecify/annotations/Nullable.class
	@set -e; \
	src="$<"; \
	out="$(dir $@)"; \
	echo "Compiling $$src (LWJGL 3.4.1 classpath)"; \
	mkdir -p "$$out"; \
	find "$$out" -maxdepth 1 \( -name "SPV.class" -o -name "SPV\$$*.class" \) -delete; \
	staging="$$(mktemp -d)"; \
	trap 'rm -rf "$$staging"' EXIT; \
	"$(BOOTJDK)/javac" -J-Djava.io.tmpdir=$(JAVAC_TMPDIR) -cp "$(OUTPUTDIR)/lwjgl:libs/lwjgl41/lwjgl.jar:libs/lwjgl41/lwjgl-shaderc.jar" -XDignore.symbol.file -d "$$staging" "$$src"; \
	find "$$staging" \( -name "SPV.class" -o -name "SPV\$$*.class" \) -exec cp {} "$$out" \;

# The iOS shims (MacosUtil, GLFWNativeCocoa) are embedded into launcher.jar
# (/macosfix/) so patchMacPlatformShims() can overwrite mod-bundled REAL copies
# of those classes inside game-directory jars (Essential et al). They are read
# from the compiled classes directory, NOT from lwjgl-3.4.1.jar: that jar must
# not carry com/mojang/blaze3d/platform (see the lwjgl rules below).
$(OUTPUTDIR)/launcher.jar: $(CLASSES)
	@set -e
	@echo "Creating $@"
	@cp -r $(SOURCEDIR)/launcher/META-INF $(basename $@)/ 2>/dev/null || true
	@mkdir -p $(basename $@)/lwjglfix
	@unzip -o -p libs/lwjgl41/lwjgl.jar org/lwjgl/system/Library.class > $(basename $@)/lwjglfix/Library.class
	@mkdir -p $(basename $@)/macosfix
	@cp $(OUTPUTDIR)/lwjgl/com/mojang/blaze3d/platform/MacosUtil.class $(basename $@)/macosfix/MacosUtil.class
	@cp $(OUTPUTDIR)/lwjgl/org/lwjgl/glfw/GLFWNativeCocoa.class $(basename $@)/macosfix/GLFWNativeCocoa.class
	@cp '$(OUTPUTDIR)/lwjgl/org/lwjgl/glfw/GLFWNativeCocoa$$Functions.class' '$(basename $@)/macosfix/GLFWNativeCocoa$$Functions.class'
	@mkdir -p $(basename $@)/launchwrapper
	@cp libs/launchwrapper-1.12.jar $(basename $@)/launchwrapper/launchwrapper-1.12.jar
	@find $(basename $@) -name '*.class' -size 0 | grep -v '\$$' && { echo "Error: found empty class files"; exit 1; } || true
	@$(BOOTJDK)/jar -cf $@ -C $(basename $@) .
	# com.apple.ios.audio must live in EXACTLY ONE jar so it is exported by
	# only one module. It stays in launcher.jar (module "launcher") and is
	# stripped from the lwjgl jars below; otherwise the Forge 26.x bootstrap
	# sees "Modules launcher and lwjgl export package com.apple.ios.audio" and
	# aborts with a ResolutionException. The class files must stay on disk
	# so they keep working from the launcher jar.

# Build LWJGL 3.3.3
$(OUTPUTDIR)/lwjgl-3.3.3.jar: $(CLASSES) $(SPV_CLASS)
	@set -e
	@echo "Creating $@"
	@mkdir -p $(OUTPUTDIR)/lwjgl33_lib
	@cd $(OUTPUTDIR)/lwjgl33_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl33_lib && find ../../libs/lwjgl -name 'lwjgl*.jar' ! -name 'lwjgl.jar' -exec $(BOOTJDK)/jar -xf {} \; && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl33_lib && $(BOOTJDK)/jar -xf "../../libs/lwjgl/lwjgl.jar" && rm -rf META-INF
	@cp -R $(OUTPUTDIR)/lwjgl/* $(OUTPUTDIR)/lwjgl33_lib/
	# Re-apply the LWJGL2 compatibility overloads from the launcher jar. The
	# official lwjgl.jar extracted above overwrites GL11/GL20/ARBShaderObjects
	# with builds that lack the ByteBuffer variants used by MC 1.8.9.
	@cd $(OUTPUTDIR)/lwjgl33_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" \
		org/lwjgl/opengl/GL11.class \
		org/lwjgl/opengl/GL20.class \
		org/lwjgl/opengl/ARBShaderObjects.class \
		org/lwjgl/openal/AL10.class
	# Forge's BootStrapLauncher builds a JPMS layer from the classpath jars. An
	# automatic module ("lwjgl", named after lwjgl.jar) exports every package
	# it contains, so leaving com.mojang.blaze3d.platform in here collides with
	# the "minecraft" module (the srg client jar also has that package):
	# "Module minecraft contains package com.mojang.blaze3d.platform, module
	# lwjgl exports package com.mojang.blaze3d.platform to minecraft" ->
	# ResolutionException, Forge never starts. MacosUtil is applied inside the
	# game jar by patchMacPlatformShims() and kept in launcher.jar (/macosfix/).
	@rm -rf $(OUTPUTDIR)/lwjgl33_lib/com/mojang/blaze3d
	@$(BOOTJDK)/jar -cf $@ -C $(OUTPUTDIR)/lwjgl33_lib .

# Build LWJGL 3.3.6
$(OUTPUTDIR)/lwjgl-3.3.6.jar: $(CLASSES) $(SPV_CLASS)
	@set -e
	@echo "Creating $@"
	@mkdir -p $(OUTPUTDIR)/lwjgl36_lib
	@cd $(OUTPUTDIR)/lwjgl36_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl36_lib && find ../../libs/lwjgl36 -name 'lwjgl*.jar' ! -name 'lwjgl.jar' -exec $(BOOTJDK)/jar -xf {} \; && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl36_lib && $(BOOTJDK)/jar -xf "../../libs/lwjgl36/lwjgl.jar" && rm -rf META-INF
	@cp -R $(OUTPUTDIR)/lwjgl/* $(OUTPUTDIR)/lwjgl36_lib/
	# See lwjgl-3.3.3: re-apply the LWJGL2 ByteBuffer compat overloads.
	@cd $(OUTPUTDIR)/lwjgl36_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" \
		org/lwjgl/opengl/GL11.class \
		org/lwjgl/opengl/GL20.class \
		org/lwjgl/opengl/ARBShaderObjects.class \
		org/lwjgl/openal/AL10.class
	# See lwjgl-3.3.3: strip com.mojang.blaze3d.platform (Forge module clash).
	@rm -rf $(OUTPUTDIR)/lwjgl36_lib/com/mojang/blaze3d
	@$(BOOTJDK)/jar -cf $@ -C $(OUTPUTDIR)/lwjgl36_lib .

$(OUTPUTDIR)/lwjgl-3.4.1.jar: $(CLASSES) $(SPV_CLASS)
	@set -e
	@echo "Creating $@"
	@mkdir -p $(OUTPUTDIR)/lwjgl41_lib
	@cd $(OUTPUTDIR)/lwjgl41_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl41_lib && find ../../libs/lwjgl41 -name 'lwjgl*.jar' ! -name 'lwjgl.jar' -exec $(BOOTJDK)/jar -xf {} \; && rm -rf META-INF
	@cd $(OUTPUTDIR)/lwjgl41_lib && $(BOOTJDK)/jar -xf "../../libs/lwjgl41/lwjgl.jar" && rm -rf META-INF
	# Re-extract lwjgl-tinyfd.jar last: lwjgl-util.jar contains a stale
	# TinyFileDialogs (boolean API) that overwrites the correct one from
	# lwjgl-tinyfd.jar (int API) due to alphabetical extraction order.
	@cd $(OUTPUTDIR)/lwjgl41_lib && $(BOOTJDK)/jar -xf "../../libs/lwjgl41/lwjgl-tinyfd.jar"
	@cp -R $(OUTPUTDIR)/lwjgl/* $(OUTPUTDIR)/lwjgl41_lib/
	# See lwjgl-3.3.3: re-apply the LWJGL2 ByteBuffer compat overloads.
	@cd $(OUTPUTDIR)/lwjgl41_lib && $(BOOTJDK)/jar -xf "../../../lwjgl.jar" \
		org/lwjgl/opengl/GL11.class \
		org/lwjgl/opengl/GL20.class \
		org/lwjgl/opengl/ARBShaderObjects.class \
		org/lwjgl/openal/AL10.class
	# Forge 26.2 builds a JPMS layer containing the classpath jars; the merged
	# org/jspecify from lwjgl-core would split the package with the real
	# org.jspecify:jspecify jar -> "Split package: org.jspecify". Strip it.
	@rm -rf $(OUTPUTDIR)/lwjgl41_lib/org/jspecify
	# See lwjgl-3.3.3: strip com.mojang.blaze3d.platform (Forge module clash).
	@rm -rf $(OUTPUTDIR)/lwjgl41_lib/com/mojang/blaze3d
	@$(BOOTJDK)/jar -cf $@ -C $(OUTPUTDIR)/lwjgl41_lib .

# Legacy alias
$(OUTPUTDIR)/lwjgl.jar: $(OUTPUTDIR)/lwjgl-3.3.3.jar
	@cp $< $@

METAL_COMPAT_PATCHES := $(shell find $(SOURCEDIR)/patchjna_agent/patched -type f 2>/dev/null)

$(OUTPUTDIR)/patchjna_agent.jar: $(CLASSES) $(METAL_COMPAT_PATCHES)
	@set -e
	@mv $(basename $@)/com/sun/jna/Platform.class $(basename $@)/com/sun/jna/Platform.class.patch
	@echo "Creating $@"
	@rm -rf $(basename $@)/patched
	@cp -R $(SOURCEDIR)/patchjna_agent/patched $(basename $@)/
	@$(BOOTJDK)/jar -cfm $@ $(SOURCEDIR)/patchjna_agent.txt -C $(basename $@) .

$(OUTPUTDIR)/cacio-init-agent.jar: $(CLASSES)
	@set -e
	@echo "Creating $@"
	@$(BOOTJDK)/jar -cfm $@ $(SOURCEDIR)/cacio_init_agent.txt -C $(basename $@) .

$(OUTPUTDIR)/f3agent.jar: $(CLASSES)
	@set -e
	@echo "Creating $@"
	@$(BOOTJDK)/jar -cfm $@ $(SOURCEDIR)/f3agent.txt -C $(basename $@) .

$(OUTPUTDIR)/fsr3-agent.jar: $(CLASSES)
	@set -e
	@echo "Creating $@"
	@mkdir -p $(basename $@)
	@cp -R $(OUTPUTDIR)/agent/. $(basename $@)/
	@$(BOOTJDK)/jar -cfm $@ $(SOURCEDIR)/fsr3_agent.txt -C $(basename $@) .

clean:
	rm -rf $(OUTPUTDIR)

.SUFFIXES: .java
.PHONY: all clean
