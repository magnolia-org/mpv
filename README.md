[libmpv](https://github.com/mpv-player/mpv) builds for [Magnolia](https://github.com/magnolia-org/magnolia).

Download it from the [releases](https://github.com/magnolia-org/mpv/releases), or build from soruce:

```bash
# linux and windows, on any system with docker
docker build -t mpv-linux -f docker/linux.Dockerfile docker
docker run --rm -v "$PWD:/mpv" mpv-linux ./build.sh linux

# macos, needs meson, cmake, ninja, pkg-config, rust and cargo-c
./build.sh macos
```

`patches/` lets an app hand mpv its own Vulkan surface, see `include/mpv/embed_vk.h` in the releases.

## License

Licensed under [MIT](LICENSE). The libraries it builds keep their own licenses, mainly the LGPL of mpv and FFmpeg. Their exact sources are listed in [sources.txt](sources.txt).
