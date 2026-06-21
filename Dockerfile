# Stage 1: build a fully static binary using musl libc
FROM alpine:3.21 AS builder

RUN apk add --no-cache \
    curl \
    gcc \
    g++ \
    gmp-dev \
    musl-dev \
    ncurses-dev \
    libffi-dev \
    xz \
    zlib-dev \
    zlib-static \
    gmp-static \
    libffi-static \
    ncurses-static \
    make

# Install ghcup and use it to get GHC + cabal
ENV BOOTSTRAP_HASKELL_NONINTERACTIVE=1
ENV BOOTSTRAP_HASKELL_NO_UPGRADE=1
ENV GHCUP_INSTALL_BASE_PREFIX=/root
ENV PATH="/root/.ghcup/bin:/root/.cabal/bin:${PATH}"

RUN curl -sSf https://get-ghcup.haskell.org | sh

# Copy only the cabal manifest first for layer caching
WORKDIR /build
COPY white-list-dns.cabal cabal.project* ./
RUN cabal update && cabal build --only-dependencies exe:white-list-dns

# Copy source and build static binary
COPY . .
RUN cabal build --ghc-options="-optl-static -optl-pthread" exe:white-list-dns \
    && cp $(cabal list-bin exe:white-list-dns) /white-list-dns

# Stage 2: minimal runtime image
FROM scratch
COPY --from=builder /white-list-dns /white-list-dns
ENTRYPOINT ["/white-list-dns"]
