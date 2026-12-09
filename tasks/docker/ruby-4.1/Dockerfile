FROM ghcr.io/datadog/images-rb/engines/ruby:4.1-gnu-gcc-gd1c928bd5cfe2e60d03d871a68497e556a8706b3

RUN apt-get update \
    && apt-get install -y --no-install-recommends xz-utils \
    && rm -rf /var/lib/apt/lists/*
