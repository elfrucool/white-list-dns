# Dockerfile for cross-compiling Haskell to Windows using Wine
# Usage: docker build -t white-list-dns-windows -f cross-compilation/windows/Dockerfile .

FROM ubuntu:22.04

# Set non-interactive frontend for package installation
ENV DEBIAN_FRONTEND=noninteractive

# Install Wine and dependencies
RUN dpkg --add-architecture i386 && \
    apt-get update && \
    apt-get install -y \
    wine64 \
    wine32 \
    winbind \
    cabextract \
    wget \
    curl \
    git \
    && rm -rf /var/lib/apt/lists/*

# Initialize Wine user directory (suppress interactive prompts)
RUN winecfg --autostart

# Install GHCup in Wine with better error handling
RUN wine bash -c "curl --proto '=https' --tlsv1.2 -sSf https://get-ghcup.haskell.org | sh -s -- -i 'ghc latest cabal latest' --install-method=bindist --no-color" || \
    (echo "GHCup installation failed, trying alternative method..." && \
     wine bash -c "curl --proto '=https' --tlsv1.2 -sSf https://get-ghcup.haskell.org | bash -s -- -i 'ghc latest cabal latest' --install-method=bindist --no-color")

# Add Wine GHC and Cabal to PATH
ENV PATH="/root/.wine/drive_c/users/root/AppData/Local/ghcup/bin:/root/.wine/drive_c/users/root/.cabal/bin:${PATH}"

# Create working directory
WORKDIR /app

# Copy project files
COPY . /app

# Update Cabal index
RUN wine cabal update

# Build the project with static linking
RUN wine cabal build --enable-executable-static --ghc-options="-optl-static -optl-pthread"

# Create output directory for the binary
RUN mkdir -p /output

# Find and copy the built executable to output directory
# Try multiple possible locations where Cabal might place the binary
RUN echo "Searching for white-list-dns.exe..." && \
    BINARY_PATH=$(find /root/.wine -name "white-list-dns.exe" -type f | head -1) && \
    if [ -n "$BINARY_PATH" ]; then \
        echo "Found binary at: $BINARY_PATH" && \
        cp "$BINARY_PATH" /output/white-list-dns.exe; \
    else \
        echo "Binary not found, listing all executables:" && \
        find /root/.wine -name "*.exe" -type f && \
        echo "Trying fallback locations..." && \
        cp dist-newstyle/build/x86_64-linux/ghc-*/white-list-dns-*/x/white-list-dns/build/white-list-dns/white-list-dns.exe /output/ 2>/dev/null || \
        cp dist/build/white-list-dns/white-list-dns.exe /output/ 2>/dev/null || \
        echo "WARNING: Binary not found in any expected location"; \
    fi

# Set the output directory as a volume
VOLUME ["/output"]

# Default command shows the built binary and its info
CMD ["sh", "-c", "ls -la /output/ && file /output/white-list-dns.exe 2>/dev/null || echo 'Binary not found'"]
