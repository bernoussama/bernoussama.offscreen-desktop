#!/usr/bin/env bash
# Symlinks this skill into every common agent harness skill directory on Omarchy.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL_NAME="$(basename "$SKILL_DIR")"

TARGET_DIRS=(
	"$HOME/.agents/skills"
	"$HOME/.agents/claude/skills"
	"$HOME/.claude/skills"
	"$HOME/.codex/skills"
	"$HOME/.gemini/config/skills"
	"$HOME/.gemini/antigravity/skills"
	"$HOME/.pi/agent/skills"
	"$HOME/.hermes/skills"
	"$HOME/.config/opencode/skills"
	"$HOME/.cursor/skills"
	"$HOME/.config/agents/skills"
)

if [[ -d "$HOME/.hermes/profiles" ]]; then
	for profile in "$HOME/.hermes/profiles"/*/; do
		[[ -d "$profile" ]] && TARGET_DIRS+=("${profile%/}/skills")
	done
fi

for dir in "${TARGET_DIRS[@]}"; do
	mkdir -p "$dir"
	dest="$dir/$SKILL_NAME"
	if [[ "$(cd "$dir" && pwd)/$SKILL_NAME" == "$SKILL_DIR" ]]; then
		continue
	fi
	if [[ -e "$dest" && ! -L "$dest" ]]; then
		echo "skip (non-symlink exists): $dest"
		continue
	fi
	ln -sfn "$SKILL_DIR" "$dest"
	echo "linked $dest -> $SKILL_DIR"
done
