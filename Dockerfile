FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        cd-discid \
        cdparanoia \
        dvdbackup \
        eject \
        ffmpeg \
        libcdio-utils \
        coreutils \
        util-linux \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY ripper.sh /app/ripper.sh

RUN chmod +x /app/ripper.sh

ENTRYPOINT ["/app/ripper.sh"]
