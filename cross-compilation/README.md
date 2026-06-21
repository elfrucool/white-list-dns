# Cross-Compilation Setup

This directory contains cross-compilation configurations for building white-list-dns on different platforms.

## Structure

```
cross-compilation/
├── README.md                 # This file - overview and documentation
└── windows/                  # Windows cross-compilation setup
    ├── Dockerfile           # Docker image with Wine + GHC
    ├── build.sh             # Build script
    └── README.md            # Windows-specific documentation
```

## Current Platforms

### Windows (x86_64)

- **Method**: Docker + Wine cross-compilation
- **Status**: Ready for testing
- **Usage**: `./cross-compilation/windows/build.sh` or `task build-windows`

## Quick Start

```bash
# Build Windows binary
task build-windows

# Or use the script directly
./cross-compilation/windows/build.sh

# Binary will be available at:
# ./bin/white-list-dns.exe
```

## Future Platforms

- **macOS**: Potential future addition using osxcross or similar
- **Windows ARM64**: Possible with ghc-toolchain improvements

## Architecture Philosophy

This setup follows these principles:

1. **Isolation**: Each platform has its own isolated build environment
2. **Reproducibility**: Docker ensures consistent builds across machines
3. **Clean Host**: No cross-compilation tools pollute the host system
4. **Maintainability**: Each platform is self-contained and documented

## Integration with Build System

The cross-compilation setup integrates with the existing Taskfile.yaml:

- `task build-windows` - Build Windows binary
- Outputs go to `./bin/` directory alongside native builds
- Uses same static linking approach as `build-static` task

## Requirements

- Docker (with ability to run containers)
- ~2GB disk space for Docker images
- Build time: ~10-20 minutes (first build), ~5 minutes (cached)

## Troubleshooting

See platform-specific README files for detailed troubleshooting information.

## Contributing

When adding a new platform:

1. Create a new subdirectory (e.g., `macos/`)
2. Follow the same structure as `windows/`
3. Add appropriate Taskfile.yaml task
4. Update this README with platform information
5. Document any special requirements or limitations
