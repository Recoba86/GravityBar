#!/bin/bash
set -eu
launcher="$(dirname "$0")/../MacOS/GravityBar"
cd "$HOME"
exec "$launcher" --codex
