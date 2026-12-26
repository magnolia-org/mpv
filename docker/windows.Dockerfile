FROM ubuntu:26.04
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates cmake curl git mingw-w64 nasm ninja-build pkg-config python3-pip
# leaves only the static ones to link with, windows has none of these dlls
RUN rm /usr/lib/gcc/x86_64-w64-mingw32/*/libstdc++.dll.a /usr/x86_64-w64-mingw32/lib/libwinpthread.dll.a
RUN pip3 install --break-system-packages meson==1.13.1
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.94.0 \
    --target x86_64-pc-windows-gnu
RUN curl -fsSL https://github.com/lu-zero/cargo-c/releases/download/v0.10.28/cargo-c-$(uname -m)-unknown-linux-musl.tar.gz \
    | tar -xz -C /root/.cargo/bin
ENV PATH=/root/.cargo/bin:$PATH
RUN git config --global --add safe.directory '*'
WORKDIR /mpv
