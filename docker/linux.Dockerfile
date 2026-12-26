# the oldest system the library runs on
FROM ubuntu:22.04
RUN apt-get update && apt-get install -y --no-install-recommends \
    autoconf automake build-essential ca-certificates cmake curl git hwdata libasound2-dev \
    libfontconfig-dev libpulse-dev libtool libwayland-dev libx11-xcb-dev libxcb1-dev libxrandr-dev \
    nasm ninja-build perl pkg-config python3-pip
RUN pip3 install meson==1.13.1
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.94.0
RUN curl -fsSL https://github.com/lu-zero/cargo-c/releases/download/v0.10.28/cargo-c-$(uname -m)-unknown-linux-musl.tar.gz \
    | tar -xz -C /root/.cargo/bin
ENV PATH=/root/.cargo/bin:$PATH
RUN git config --global --add safe.directory '*'
WORKDIR /mpv
