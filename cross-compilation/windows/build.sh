#!/bin/bash
# Build script for cross-compiling white-list-dns to Windows using Docker + Wine

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Project root directory
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CROSS_COMPILATION_DIR="$PROJECT_ROOT/cross-compilation/windows"
BINARY_OUTPUT_DIR="$PROJECT_ROOT/bin"

echo -e "${GREEN}Building white-list-dns for Windows using Docker + Wine${NC}"
echo "Project root: $PROJECT_ROOT"
echo "Cross-compilation directory: $CROSS_COMPILATION_DIR"
echo "Binary output directory: $BINARY_OUTPUT_DIR"
echo ""

# Ensure output directory exists
mkdir -p "$BINARY_OUTPUT_DIR"

# Build Docker image
echo -e "${YELLOW}Building Docker image...${NC}"
cd "$PROJECT_ROOT"
docker build -t white-list-dns-windows -f cross-compilation/windows/Dockerfile .

# Run container and extract binary
echo -e "${YELLOW}Running build container and extracting binary...${NC}"
docker run --rm -v "$BINARY_OUTPUT_DIR:/output" white-list-dns-windows

# Check if binary was created
if [ -f "$BINARY_OUTPUT_DIR/white-list-dns.exe" ]; then
    echo -e "${GREEN}✓ Windows binary built successfully!${NC}"
    echo "Binary location: $BINARY_OUTPUT_DIR/white-list-dns.exe"
    
    # Show binary info
    echo -e "${YELLOW}Binary information:${NC}"
    ls -lh "$BINARY_OUTPUT_DIR/white-list-dns.exe"
    file "$BINARY_OUTPUT_DIR/white-list-dns.exe" 2>/dev/null || echo "Unable to determine file type"
else
    echo -e "${RED}✗ Build failed - no binary found${NC}"
    echo "Check the build output above for errors"
    exit 1
fi
