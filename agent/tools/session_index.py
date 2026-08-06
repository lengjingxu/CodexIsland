#!/usr/bin/env python3
"""Index a read-only Codex TaskSession into the local Task board."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from task_board import append_event_record, default_db, ensure_project, ensure_schema, now, open_db


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path)
    parser.add_argument("--session-id", required=True)
    parser.add_argument("--codex-thread-id", required=True)
    parser.add_argument("--project-id", required=True)
    parser.add_argument("--task-id")
    parser.add_argument("--role", required=True)
    parser.add_argument("--status", default="active")
    parser.add_argument("--title")
    parser.add_argument("--workspace")
    parser.add_argument("--summary")
    parser.add_argument("--deep-link")
    args = parser.parse_args()

    db = args.db or default_db()
    timestamp = now()
    try:
        with open_db(db) as connection:
            ensure_schema(connection)
            ensure_project(connection, args.project_id)
            connection.execute(
                """
                INSERT INTO task_sessions(
                    session_id, codex_thread_id, project_id, task_id, role,
                    status, title, workspace, deep_link, summary,
                    started_at, last_event_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(session_id) DO UPDATE SET
                    codex_thread_id = excluded.codex_thread_id,
                    project_id = excluded.project_id,
                    task_id = excluded.task_id,
                    role = excluded.role,
                    status = excluded.status,
                    title = excluded.title,
                    workspace = excluded.workspace,
                    deep_link = excluded.deep_link,
                    summary = excluded.summary,
                    last_event_at = excluded.last_event_at
                """,
                (
                    args.session_id,
                    args.codex_thread_id,
                    args.project_id,
                    args.task_id,
                    args.role,
                    args.status,
                    args.title,
                    args.workspace,
                    args.deep_link or f"codex://threads/{args.codex_thread_id}",
                    args.summary,
                    timestamp,
                    timestamp,
                ),
            )
            if args.task_id:
                connection.execute(
                    """
                    INSERT INTO task_session_links(task_id, session_id, relation, is_primary)
                    VALUES (?, ?, 'execution', 0)
                    ON CONFLICT(task_id, session_id) DO NOTHING
                    """,
                    (args.task_id, args.session_id),
                )
                event_id = append_event_record(
                    connection,
                    task_id=args.task_id,
                    session_id=args.session_id,
                    event_type="session.indexed",
                    source="session_index",
                    payload={"role": args.role, "status": args.status},
                )
                connection.execute(
                    "UPDATE task_sessions SET last_event_id = ?, runtime_status = ?, observed_at = ? WHERE session_id = ?",
                    (event_id, args.status, timestamp, args.session_id),
                )
            connection.commit()
    except Exception as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1

    print(json.dumps({"status": "indexed", "session_id": args.session_id, "database": str(db)}, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
