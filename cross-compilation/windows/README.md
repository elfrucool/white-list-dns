# Windows Cross-Compilation Setup

This directory contains the Docker + Wine setup for building Windows binaries of white-list-dns from Linux.

## Overview

The approach uses a Docker container with Wine to run the Windows version of GHC and Cabal, providing a clean, isolated environment for cross-compilation.

## Files

- `Dockerfile` - Docker image with Wine, GHCup, and build environment
- `build.sh` - Build script that orchestrates the Docker build and binary extraction
- `README.md` - This file

## Usage

### Quick Build

```bash
# From project root
./cross-compilation/windows/build.sh
```

### Manual Docker Build

```bash
# Build the Docker image
docker build -t white-list-dns-windows -f cross-compilation/windows/Dockerfile .

# Run the build and extract binary
docker run --rm -v $(pwd)/bin:/output white-list-dns-windows
```

## Output

The Windows binary will be placed in `./bin/white-list-dns.exe`.

## How It Works

1. **Base Image**: Ubuntu 22.04 with Wine installed
2. **Toolchain**: GHCup installs GHC and Cabal inside Wine
3. **Build Process**: Wine runs Windows Cabal to build the project
4. **Extraction**: Binary is copied from the Wine environment to host

## Requirements

- Docker (with ability to run containers)
- Sufficient disk space (~2GB for Docker image)
- Build time: ~10-20 minutes for first build (cached for subsequent builds)

## Troubleshooting

### Common Issues

1. **Wine configuration errors**: Usually resolved by rebuilding the image
2. **GHCup installation fails**: Network issues or Wine version problems
3. **Binary not found**: Cabal may have placed it in a different location

### Debug Mode

To debug build issues:

```bash
# Run interactive container
docker run -it --rm -v $(pwd):/app -w /app white-list-dns-windows bash

# Inside container, manually run build
wine cabal build --enable-executable-static
find /root/.wine -name "white-list-dns.exe"
```

### Clean Up

```bash
# Remove Docker image
docker rmi white-list-dns-windows

# Clean Docker cache
docker system prune -f
```

## Windows Service Installation

After building the Windows binary, you can install it as a Windows service for automatic startup and DNS filtering.

### PowerShell Installation (Admin Required)

Run these commands in PowerShell **as Administrator**:

```powershell
# Create installation directory
New-Item -ItemType Directory -Force -Path "C:\Program Files\white-list-dns"

# Copy executable and create config directory
Copy-Item "white-list-dns.exe" "C:\Program Files\white-list-dns\"
New-Item -ItemType Directory -Force -Path "C:\Program Files\white-list-dns\config"

# Create default configuration file
@"
port = 53
whitelist = C:\Program Files\white-list-dns\config\whitelist.txt
upstream = 8.8.8.8:53
upstream = 1.1.1.1:53
timeout-seconds = 2
retries = 2
"@ | Out-File -FilePath "C:\Program Files\white-list-dns\config\white-list-dns.conf" -Encoding UTF8

# Create default whitelist
@"
# Example whitelist - add your domains here
google.com
haskell.org
github.com
"@ | Out-File -FilePath "C:\Program Files\white-list-dns\config\whitelist.txt" -Encoding UTF8

# Create and install the Windows service
New-Service -Name "white-list-dns" -BinaryPathName "C:\Program Files\white-list-dns\white-list-dns.exe --config C:\Program Files\white-list-dns\config\white-list-dns.conf" -DisplayName "White List DNS" -Description "Whitelist-filtering DNS proxy" -StartupType Automatic

# Start the service
Start-Service -Name "white-list-dns"

# Verify service is running
Get-Service -Name "white-list-dns"
```

### Configuration Files Location

- **Executable**: `C:\Program Files\white-list-dns\white-list-dns.exe`
- **Configuration**: `C:\Program Files\white-list-dns\config\white-list-dns.conf`
- **Whitelist**: `C:\Program Files\white-list-dns\config\whitelist.txt`

Edit these files to customize your DNS filtering rules.

### Setting as System DNS Server

#### PowerShell Method (Admin Required)

```powershell
# Get current network adapters
Get-NetAdapter | Where-Object {$_.Status -eq "Up"}

# Set DNS for all active adapters (replace with your adapter name if needed)
Get-NetAdapter | Where-Object {$_.Status -eq "Up"} | ForEach-Object {
    Set-DnsClientServerAddress -InterfaceAlias $_.Name -ServerAddresses "127.0.0.1"
}

# Verify DNS settings
Get-DnsClientServerAddress | Where-Object {$_.AddressFamily -eq "IPv4"}
```

#### GUI Method (Click-Click-Click)

For users who prefer the graphical interface:

1. **Open Network Settings**: Right-click the network icon in system tray → "Network & Internet settings"
2. **Change Adapter Options**: Click "Change adapter options"
3. **Properties**: Right-click your active network connection → "Properties"
4. **TCP/IP Settings**: Select "Internet Protocol Version 4 (TCP/IPv4)" → "Properties"
5. **Set DNS**: Choose "Use the following DNS server addresses" and enter:
   - Preferred DNS server: `127.0.0.1`
   - Alternate DNS server: `8.8.8.8` (fallback)

**Tutorial Reference**: [Microsoft Official Guide - Change TCP/IP settings](https://support.microsoft.com/en-us/windows/change-tcp-ip-settings-15e2a022-4e1e-8c7b-5ba9-40b8b7e7e4c5)

### Service Management

```powershell
# Check service status
Get-Service -Name "white-list-dns"

# Stop the service
Stop-Service -Name "white-list-dns"

# Start the service
Start-Service -Name "white-list-dns"

# Restart after config changes
Restart-Service -Name "white-list-dns"

# View service logs
Get-EventLog -LogName Application -Source "white-list-dns" -Newest 20
```

### Rollback and Uninstallation

#### Remove Service and Restore DNS

```powershell
# Stop and remove the service
Stop-Service -Name "white-list-dns"
Remove-Service -Name "white-list-dns"

# Restore original DNS settings (Google DNS as example)
Get-NetAdapter | Where-Object {$_.Status -eq "Up"} | ForEach-Object {
    Set-DnsClientServerAddress -InterfaceAlias $_.Name -ServerAddresses "8.8.8.8", "1.1.1.1"
}

# Remove program files (optional)
Remove-Item -Recurse -Force "C:\Program Files\white-list-dns"
```

#### GUI Rollback

1. **Restore DNS**: Follow the GUI steps above but set DNS to:
   - Preferred: `8.8.8.8` (Google DNS)
   - Alternate: `1.1.1.1` (Cloudflare DNS)
2. **Remove Service**: Open Services app (`services.msc`), find "White List DNS", right-click → Stop, then Delete
3. **Remove Files**: Delete `C:\Program Files\white-list-dns\` folder

### Troubleshooting Windows Service

**Service won't start:**
```powershell
# Check event logs for errors
Get-EventLog -LogName Application -Newest 50 | Where-Object {$_.Source -like "*white-list-dns*"}

# Test executable manually
cd "C:\Program Files\white-list-dns"
.\white-list-dns.exe --config config\white-list-dns.conf
```

**DNS not working:**
```powershell
# Test DNS resolution
nslookup google.com 127.0.0.1

# Check if service is listening
netstat -an | findstr ":53"

# Test with external DNS
nslookup google.com 8.8.8.8
```

**Port 53 permission issues:**
Windows may require admin privileges to bind port 53. If you get permission errors, either:
1. Run the service as Local System (default for services)
2. Use a different port (e.g., 5353) and configure port forwarding

## Future Enhancements

- Multi-stage builds to reduce image size
- Caching for faster builds
- Support for other Windows architectures (ARM64)
- Integration with CI/CD pipelines
- Windows installer (MSI) creation for easier deployment
