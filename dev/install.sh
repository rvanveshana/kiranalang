#!/usr/bin/env sh
# KiranaLang Official Linux & macOS Installer
# Usage: curl -fsSL https://rvanveshana.github.io/kiranalang/install.sh | sh
# Optional: KIRANA_VERSION=v0.3.0 curl -fsSL https://rvanveshana.github.io/kiranalang/install.sh | sh

set -eu

REPO="rvanveshana/kiranalang"
INSTALL_DIR="${KIRANA_INSTALL_DIR:-$HOME/.local/kirana}"

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"

case "$OS" in
  linux)  PLATFORM="linux" ;;
  darwin) PLATFORM="macos" ;;
  *)
    echo "Unsupported OS: $OS" >&2
    exit 1
    ;;
esac

case "$ARCH" in
  x86_64|amd64) ARCH_NAME="x86_64" ;;
  aarch64|arm64) ARCH_NAME="aarch64" ;;
  *)
    echo "Unsupported architecture: $ARCH" >&2
    exit 1
    ;;
esac

ARCHIVE="kirana-${PLATFORM}-${ARCH_NAME}.tar.gz"
if [ -n "${KIRANA_VERSION:-}" ]; then
  BASE_URL="https://github.com/${REPO}/releases/download/${KIRANA_VERSION}"
  echo "Installing KiranaLang ${KIRANA_VERSION} (${PLATFORM}/${ARCH_NAME})..."
else
  BASE_URL="https://github.com/${REPO}/releases/latest/download"
  echo "Installing latest KiranaLang release (${PLATFORM}/${ARCH_NAME})..."
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

curl -fsSL "${BASE_URL}/${ARCHIVE}" -o "${TMP_DIR}/${ARCHIVE}"

if curl -fsSL "${BASE_URL}/SHA256SUMS.txt" -o "${TMP_DIR}/SHA256SUMS.txt" 2>/dev/null; then
  EXPECTED="$(grep " ${ARCHIVE}\$" "${TMP_DIR}/SHA256SUMS.txt" | awk '{print $1}' | head -n 1 || true)"
  if [ -n "$EXPECTED" ]; then
    if command -v sha256sum >/dev/null 2>&1; then
      ACTUAL="$(sha256sum "${TMP_DIR}/${ARCHIVE}" | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
      ACTUAL="$(shasum -a 256 "${TMP_DIR}/${ARCHIVE}" | awk '{print $1}')"
    else
      ACTUAL=""
    fi
    if [ -n "$ACTUAL" ] && [ "$ACTUAL" != "$EXPECTED" ]; then
      echo "SHA-256 checksum mismatch! Expected $EXPECTED, got $ACTUAL" >&2
      exit 1
    fi
    [ -n "$ACTUAL" ] && echo "SHA-256 checksum verified."
  fi
fi

rm -rf "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR" "${TMP_DIR}/extract"
tar -xzf "${TMP_DIR}/${ARCHIVE}" -C "${TMP_DIR}/extract"

# Flatten single top-level directory if present
FIRST_DIR="$(find "${TMP_DIR}/extract" -mindepth 1 -maxdepth 1 -type d | head -n 1 || true)"
ITEM_COUNT="$(find "${TMP_DIR}/extract" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
if [ "$ITEM_COUNT" = "1" ] && [ -n "$FIRST_DIR" ]; then
  cp -R "${FIRST_DIR}/." "$INSTALL_DIR/"
else
  cp -R "${TMP_DIR}/extract/." "$INSTALL_DIR/"
fi

chmod +x "${INSTALL_DIR}/kirana" "${INSTALL_DIR}/kirana-lsp" 2>/dev/null || true

EXPORT_LINE="export PATH=\"${INSTALL_DIR}:\$PATH\""
PROFILE_FILE=""
if [ -n "${ZSH_VERSION:-}" ] || [ "${SHELL:-}" = "/bin/zsh" ] || [ -f "$HOME/.zshrc" ]; then
  PROFILE_FILE="$HOME/.zshrc"
elif [ -f "$HOME/.bashrc" ]; then
  PROFILE_FILE="$HOME/.bashrc"
else
  PROFILE_FILE="$HOME/.profile"
fi

if ! grep -qs "${INSTALL_DIR}" "$PROFILE_FILE" 2>/dev/null; then
  printf '\n# KiranaLang\n%s\n' "$EXPORT_LINE" >> "$PROFILE_FILE"
  echo "Added ${INSTALL_DIR} to PATH in ${PROFILE_FILE}"
fi

echo ""
echo "KiranaLang installed successfully to ${INSTALL_DIR}"
"${INSTALL_DIR}/kirana" --version || true
echo "Run 'source ${PROFILE_FILE}' or open a new terminal to use 'kirana'."
