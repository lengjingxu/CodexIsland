#!/usr/bin/env python3
"""Evidence helper that keeps evidence writes separate from session reads."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from task_board import cmd_add_evidence, default_db


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=default_db())
    parser.add_argument("--task-id", required=True)
    parser.add_argument("--session-id")
    parser.add_argument("--kind", required=True)
    parser.add_argument("--reference")
    parser.add_argument("--summary", required=True)
    parser.add_argument("--verified-at")
    parser.add_argument("--source")
    parser.add_argument("--evidence-id")
    args = parser.parse_args()
    try:
        print(json.dumps(cmd_add_evidence(args), ensure_ascii=False, indent=2))
    except Exception as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
