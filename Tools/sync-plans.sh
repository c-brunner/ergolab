#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Christian Brunner
# Keeps the copy of the architecture document in Plans/ equal to ARCHITECTURE.md (run before every commit that changes either).
set -e
cd "$(dirname "$0")/.."
cp ARCHITECTURE.md Plans/ergolab-architecture.md
echo "Plans/ergolab-architecture.md updated from ARCHITECTURE.md"
