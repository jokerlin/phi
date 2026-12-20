#!/usr/bin/env sh
# Phi Coding Agent installer for macOS and Linux
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/jokerlin/phi/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/jokerlin/phi/main/install.sh | PHI_VERSION=1.10.0 sh

set -eu

REPO="${PHI_GITHUB_REPO:-jokerlin/phi}"
PHI_HOME="${PHI_CODING_AGENT_DIR:-$HOME/.phi/agent}"
INSTALL_ROOT="$PHI_HOME/install"
RELEASES_DIR="$INSTALL_ROOT/releases"
AGENT_BIN_DIR="$PHI_HOME/bin"
USER_BIN_DIR="${PHI_INSTALL_BIN_DIR:-$HOME/.local/bin}"

log() {
	printf '%s\n' "$*"
}

fail() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

curl_retry() {
	_attempt=1
	while :; do
		if curl "$@"; then
			return 0
		fi
		if [ "$_attempt" -ge 4 ]; then
			return 1
		fi
		_attempt=$((_attempt + 1))
		sleep 1
	done
}

need_cmd curl
need_cmd tar
need_cmd uname

OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"

case "$OS_RAW" in
	Darwin) OS="darwin" ;;
	Linux) OS="linux" ;;
	*) fail "Unsupported operating system: $OS_RAW (use install.ps1 on Windows)" ;;
esac

case "$ARCH_RAW" in
	arm64|aarch64) ARCH="arm64" ;;
	x86_64|amd64) ARCH="x64" ;;
	*) fail "Unsupported CPU architecture: $ARCH_RAW" ;;
esac

PLATFORM="${OS}-${ARCH}"
ASSET_NAME="phi-${PLATFORM}.tar.gz"

if [ -n "${PHI_VERSION:-}" ]; then
	VERSION="${PHI_VERSION#v}"
	TAG="v${VERSION}"
else
	log "==> Checking latest Phi release from ${REPO}..."
	RELEASE_JSON="$(curl_retry -fsSL "https://api.github.com/repos/${REPO}/releases/latest")" ||
		fail "Could not fetch latest release from https://api.github.com/repos/${REPO}/releases/latest"
	TAG="$(printf '%s\n' "$RELEASE_JSON" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
	[ -n "$TAG" ] || fail "Could not determine latest release tag from GitHub API"
	VERSION="${TAG#v}"
fi

BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

log "==> Downloading ${ASSET_NAME} (${TAG})..."
curl_retry -fL --progress-bar "${BASE_URL}/${ASSET_NAME}" -o "${TMP_DIR}/${ASSET_NAME}" ||
	fail "Failed to download ${BASE_URL}/${ASSET_NAME}"

if curl_retry -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMP_DIR}/SHA256SUMS" 2>/dev/null; then
	EXPECTED_SHA="$(awk -v asset="$ASSET_NAME" '$2 == asset || $2 == "*"asset { print $1; exit }' "${TMP_DIR}/SHA256SUMS")"
	if [ -n "$EXPECTED_SHA" ]; then
		if command -v sha256sum >/dev/null 2>&1; then
			ACTUAL_SHA="$(sha256sum "${TMP_DIR}/${ASSET_NAME}" | awk '{print $1}')"
		elif command -v shasum >/dev/null 2>&1; then
			ACTUAL_SHA="$(shasum -a 256 "${TMP_DIR}/${ASSET_NAME}" | awk '{print $1}')"
		else
			ACTUAL_SHA="$EXPECTED_SHA"
		fi
		[ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] || fail "SHA256 checksum mismatch for ${ASSET_NAME}"
	fi
fi

TARGET_DIR="${RELEASES_DIR}/${VERSION}"
STAGE_DIR="${TMP_DIR}/extracted"
mkdir -p "$STAGE_DIR" "$RELEASES_DIR" "$AGENT_BIN_DIR" "$USER_BIN_DIR"

tar -xzf "${TMP_DIR}/${ASSET_NAME}" -C "$STAGE_DIR"
[ -x "${STAGE_DIR}/phi/phi" ] || fail "Archive ${ASSET_NAME} did not contain phi/phi executable"

rm -rf "$TARGET_DIR"
mv "${STAGE_DIR}/phi" "$TARGET_DIR"
chmod +x "${TARGET_DIR}/phi"

printf '%s\n' "$VERSION" > "${INSTALL_ROOT}/current-version"
ln -sfn "$TARGET_DIR" "${INSTALL_ROOT}/current"
ln -sfn "${TARGET_DIR}/phi" "${AGENT_BIN_DIR}/phi"
ln -sfn "${TARGET_DIR}/phi" "${USER_BIN_DIR}/phi"

INSTALLED_VERSION="$("${USER_BIN_DIR}/phi" --version 2>/dev/null || true)"
log ""
log "==> Phi v${INSTALLED_VERSION:-$VERSION} installed!"
log "    Binary:  ${USER_BIN_DIR}/phi"
log "    Config:  ${PHI_HOME}"

case ":${PATH}:" in
	*":${USER_BIN_DIR}:"*|*":${AGENT_BIN_DIR}:"*) ;;
	*)
		log ""
		log "Note: Add ${USER_BIN_DIR} to your PATH to run 'phi' from anywhere:"
		log "  export PATH=\"${USER_BIN_DIR}:\$PATH\""
		;;
esac

if [ -f "$HOME/.pi/agent/auth.json" ] && [ ! -f "${PHI_HOME}/auth.json" ]; then
	log ""
	log "Tip: Run 'phi' and enter '/login' to sign in (or copy ~/.pi/agent/auth.json to ${PHI_HOME}/auth.json on this machine)."
fi
