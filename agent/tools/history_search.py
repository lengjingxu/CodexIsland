#!/usr/bin/env python3
"""Read-only history search facade for the Codex Concierge Agent."""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from pathlib import Path

from task_board import default_db, open_db


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("query")
    parser.add_argument("--db", type=Path, default=default_db())
    parser.add_argument("--limit", type=int, default=20)
    args = parser.parse_args()

    try:
        with open_db(args.db, read_only=True) as connection:
            rows = connection.execute(
                """
                SELECT t.task_id, t.project_id, p.name AS project_name,
                       t.title, t.status, t.result, t.updated_at
                FROM tasks_fts f
                JOIN tasks t ON t.task_id = f.task_id
                JOIN projects p ON p.project_id = t.project_id
                WHERE tasks_fts MATCH ?
                ORDER BY t.updated_at DESC LIMIT ?
                """,
                (args.query, args.limit),
            ).fetchall()
    except (OSError, sqlite3.Error) as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1

    print(json.dumps({"status": "ok", "query": args.query, "results": [dict(row) for row in rows]}, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
