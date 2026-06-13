#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIN_GO_VERSION="${RIGSCOPE_MIN_GO_VERSION:-1.24.0}"
GO_INSTALL_DIR="${RIGSCOPE_GO_INSTALL_DIR:-/usr/local/go}"
GO_URL_BASE="${RIGSCOPE_GO_URL_BASE:-https://go.dev/dl}"

log() {
  printf '[rigscope-prereqs] %s\n' "$*"
}

warn() {
  printf '[rigscope-prereqs] warning: %s\n' "$*" >&2
}

die() {
  printf '[rigscope-prereqs] error: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

sudo_cmd() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    "$@"
  else
    need_cmd sudo || die "sudo is required for installing system packages and Go"
    sudo "$@"
  fi
}

version_ge() {
  local current="$1" required="$2"
  [[ "$(printf '%s\n%s\n' "$required" "$current" | sort -V | head -n1)" == "$required" ]]
}

installed_go_version() {
  if ! need_cmd go; then
    return 1
  fi
  go version | awk '{print $3}' | sed 's/^go//'
}

go_arch() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'amd64' ;;
    aarch64|arm64) printf 'arm64' ;;
    armv6l) printf 'armv6l' ;;
    *) die "unsupported CPU architecture: $(uname -m)" ;;
  esac
}

install_system_packages() {
  if need_cmd apt-get; then
    log "installing Debian/Ubuntu packages"
    sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get update
    sudo_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      build-essential \
      ca-certificates \
      curl \
      git \
      gzip \
      tar
    return
  fi

  if need_cmd dnf; then
    log "installing Fedora/RHEL packages"
    sudo_cmd dnf install -y \
      ca-certificates \
      curl \
      gcc \
      git \
      glibc-devel \
      gzip \
      make \
      tar
    return
  fi

  if need_cmd yum; then
    log "installing RHEL/CentOS packages"
    sudo_cmd yum install -y \
      ca-certificates \
      curl \
      gcc \
      git \
      glibc-devel \
      gzip \
      make \
      tar
    return
  fi

  if need_cmd pacman; then
    log "installing Arch packages"
    sudo_cmd pacman -Sy --needed --noconfirm \
      base-devel \
      ca-certificates \
      curl \
      git \
      gzip \
      tar
    return
  fi

  if need_cmd zypper; then
    log "installing openSUSE packages"
    sudo_cmd zypper --non-interactive install \
      ca-certificates \
      curl \
      gcc \
      git \
      glibc-devel \
      gzip \
      make \
      tar
    return
  fi

  die "unsupported package manager. Install curl, git, tar, gzip, gcc, make, and libc headers manually."
}

latest_go_version() {
  local version
  version="$(curl -fsSL 'https://go.dev/VERSION?m=text' | sed -n '1s/^go//p')"
  [[ -n "$version" ]] || die "could not determine latest Go version from go.dev"
  printf '%s' "$version"
}

install_go() {
  local current latest arch tarball url tmpdir
  current="$(installed_go_version || true)"
  if [[ -n "$current" ]] && version_ge "$current" "$MIN_GO_VERSION"; then
    log "Go $current is already installed"
    return
  fi

  latest="$(latest_go_version)"
  if ! version_ge "$latest" "$MIN_GO_VERSION"; then
    die "latest Go from go.dev is $latest, which is older than required $MIN_GO_VERSION"
  fi

  arch="$(go_arch)"
  tarball="go${latest}.linux-${arch}.tar.gz"
  url="${GO_URL_BASE}/${tarball}"
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' RETURN

  log "installing Go $latest to $GO_INSTALL_DIR"
  curl -fL "$url" -o "$tmpdir/$tarball"
  sudo_cmd rm -rf "$GO_INSTALL_DIR"
  sudo_cmd tar -C "$(dirname "$GO_INSTALL_DIR")" -xzf "$tmpdir/$tarball"
  sudo_cmd ln -sfn "$GO_INSTALL_DIR/bin/go" /usr/local/bin/go
  sudo_cmd ln -sfn "$GO_INSTALL_DIR/bin/gofmt" /usr/local/bin/gofmt
  printf '%s\n' 'export PATH=/usr/local/go/bin:$PATH' | sudo_cmd tee /etc/profile.d/go.sh >/dev/null
}

check_toolchain() {
  local go_version
  need_cmd git || die "git is not on PATH after installation"
  need_cmd curl || die "curl is not on PATH after installation"
  need_cmd gcc || die "gcc is not on PATH after installation"
  need_cmd go || die "go is not on PATH after installation"

  go_version="$(installed_go_version)"
  version_ge "$go_version" "$MIN_GO_VERSION" || die "Go $go_version is installed, but rigscope requires $MIN_GO_VERSION or newer"

  log "toolchain ready: $(go version)"
}

download_modules() {
  log "downloading Go modules"
  (cd "$ROOT_DIR" && go mod download)
}

print_runtime_notes() {
  log "checking optional GPU runtime libraries"

  if ldconfig -p 2>/dev/null | grep -q 'libnvidia-ml\.so'; then
    log "NVML found: NVIDIA collector can load libnvidia-ml"
  else
    warn "NVML not found. This is only needed for NVIDIA GPU telemetry; install your NVIDIA driver package if required."
  fi

  if ldconfig -p 2>/dev/null | grep -q 'librocm_smi64\.so'; then
    log "ROCm SMI found: ROCm collector can load librocm_smi64"
  else
    warn "ROCm SMI not found. This is only needed for ROCm GPU telemetry; install ROCm SMI if required."
  fi
}

verify_build() {
  log "verifying rigscope builds"
  (cd "$ROOT_DIR" && go build ./cmd/rigscope)
  rm -f "$ROOT_DIR/rigscope"
}

main() {
  [[ "$(uname -s)" == "Linux" ]] || die "this installer currently supports Linux only"
  install_system_packages
  install_go
  check_toolchain
  download_modules
  verify_build
  print_runtime_notes
  log "done. Start the dev runner with: ./rigscope-dev.sh"
}

main "$@"
