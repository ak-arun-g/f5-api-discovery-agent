#!/bin/bash
# Suppress the upstream Fluent Bit startup banner from container logs.
# Banner lines match: version header, copyright/URL lines, ASCII art, blank lines.
# All operational log lines begin with a [YYYY/MM/DD HH:MM:SS.mmm] timestamp.
set -o pipefail

exec /opt/f5/api-discovery-agent/bin/f5-api-discovery-agent "$@" 2>&1 | \
    grep --line-buffered -vE \
        '^Fluent Bit v[0-9]|^\* |^[_|\\]|^[[:space:]]*$' | \
    sed --unbuffered 's/\[fluent bit\]/[f5-api-discovery-agent]/g'
