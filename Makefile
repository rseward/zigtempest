ZIG    ?= zig

build:
	$(ZIG) build

run:
	$(ZIG) build run

# Build with release optimization.
build-release:
	$(ZIG) build --release=fast

# Pin to glibc 2.42 (Bazzite's glibc version) so the binary built on this
# (newer-glibc) host doesn't fail on Bazzite with a GLIBC_x.xx not found
# error. Zig 0.15.2 bundles its own glibc, so no sysroot flag is needed
# (this project's build.zig defines no -Dsysroot option).
build-bazzite:
	$(ZIG) build -Dtarget=x86_64-linux-gnu.2.42 --release=fast

# Cross-compile for Raspberry Pi (aarch64, Wayland + GLES 3).
# Deferred until after play testing: raylib links aarch64 system libs
# (EGL, wayland-client, xkbcommon, GLESv2) that need a pi cross-sysroot,
# and this build.zig defines no -Dsysroot option yet (vgame's does —
# zigtempest would need to add one and forward it to the vgame dep).
build-pi:
	$(ZIG) build \
	    -Dtarget=aarch64-linux-gnu \
	    -Dlinux_display_backend=wayland \
	    -Dopengl_version=gles_3 \
	    --release=fast

# Flatpak packaging is not ported to zigtempest yet — see zigvectorgames/flatpak/.
flatpak:
	@echo "flatpak: not implemented yet for zigtempest (port zigvectorgames/flatpak/)" && exit 1

flatpak-publish:
	@echo "flatpak-publish: not implemented yet for zigtempest" && exit 1

# Remove all build outputs and the Zig build cache.
clean:
	rm -rf zig-out .zig-cache

.PHONY: build build-release build-bazzite build-pi run flatpak flatpak-publish clean