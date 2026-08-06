#!/usr/bin/env python3
"""Small, dependency-free Task board CLI for the Codex Concierge Agent."""

from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable


STATUSES = {
    "inbox",
    "planning",
    "running",
    "waiting_user",
    "blocked",
    "verifying",
    "completed",
    "partial",
    "failed",
    "cancelled",
    "archived",
}


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def new_id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex}"


def default_db() -> Path:
    configured = os.environ.get("CODEXISLAND_TASK_DB")
    if configured:
        return Path(configured).expanduser()
    return Path.home() / "Library/Application Support/CodexIsland/tasks.sqlite3"


def open_db(path: Path, read_only: bool = False) -> sqlite3.Connection:
    path = path.expanduser()
    if read_only:
        if not path.exists():
            raise FileNotFoundError(f"task database does not exist: {path}")
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        connection = sqlite3.connect(path)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA foreign_keys = ON")
    connection.execute("PRAGMA busy_timeout = 5000")
    return connection


def ensure_schema(connection: sqlite3.Connection) -> None:
    connection.executescript(
        """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS projects (
            project_id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            root_path TEXT,
            codex_project_path TEXT,
            repository TEXT,
            branch TEXT,
            last_seen_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS tasks (
            task_id TEXT PRIMARY KEY,
            project_id TEXT NOT NULL,
            title TEXT NOT NULL,
            goal TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'inbox',
            revision INTEGER NOT NULL DEFAULT 0,
            status_source TEXT NOT NULL DEFAULT 'agent',
            status_reason TEXT,
            last_analyzed_at TEXT,
            priority TEXT NOT NULL DEFAULT 'normal',
            acceptance_criteria TEXT NOT NULL DEFAULT '[]',
            result TEXT,
            next_action TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            completed_at TEXT,
            FOREIGN KEY(project_id) REFERENCES projects(project_id)
        );
        CREATE TABLE IF NOT EXISTS agent_conversations (
            conversation_id TEXT PRIMARY KEY,
            codex_thread_id TEXT NOT NULL UNIQUE,
            project_id TEXT,
            role TEXT NOT NULL DEFAULT 'manager',
            status TEXT NOT NULL DEFAULT 'active',
            last_seen_event_id TEXT,
            last_synced_task_revision INTEGER NOT NULL DEFAULT 0,
            analysis_cursor TEXT,
            last_message_at TEXT,
            last_event_at TEXT,
            FOREIGN KEY(project_id) REFERENCES projects(project_id)
        );
        CREATE TABLE IF NOT EXISTS task_sessions (
            session_id TEXT PRIMARY KEY,
            codex_thread_id TEXT NOT NULL UNIQUE,
            project_id TEXT NOT NULL,
            task_id TEXT,
            role TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'active',
            runtime_status TEXT,
            observed_at TEXT,
            last_event_id TEXT,
            attempt INTEGER NOT NULL DEFAULT 1,
            parent_session_id TEXT,
            end_reason TEXT,
            title TEXT,
            workspace TEXT,
            deep_link TEXT,
            summary TEXT,
            started_at TEXT,
            last_event_at TEXT,
            ended_at TEXT,
            FOREIGN KEY(project_id) REFERENCES projects(project_id),
            FOREIGN KEY(task_id) REFERENCES tasks(task_id)
        );
        CREATE TABLE IF NOT EXISTS task_session_links (
            task_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            relation TEXT NOT NULL DEFAULT 'execution',
            is_primary INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(task_id, session_id),
            FOREIGN KEY(task_id) REFERENCES tasks(task_id),
            FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
        );
        CREATE TABLE IF NOT EXISTS agent_messages (
            message_id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL,
            sequence INTEGER NOT NULL,
            role TEXT NOT NULL,
            content TEXT NOT NULL,
            created_at TEXT NOT NULL,
            FOREIGN KEY(conversation_id) REFERENCES agent_conversations(conversation_id)
        );
        CREATE TABLE IF NOT EXISTS evidence (
            evidence_id TEXT PRIMARY KEY,
            task_id TEXT NOT NULL,
            session_id TEXT,
            kind TEXT NOT NULL,
            reference TEXT,
            summary TEXT NOT NULL,
            verified_at TEXT,
            source TEXT,
            FOREIGN KEY(task_id) REFERENCES tasks(task_id),
            FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
        );
        CREATE TABLE IF NOT EXISTS events (
            event_id TEXT PRIMARY KEY,
            task_id TEXT,
            session_id TEXT,
            event_type TEXT NOT NULL,
            source TEXT NOT NULL,
            payload_json TEXT NOT NULL DEFAULT '{}',
            occurred_at TEXT NOT NULL,
            FOREIGN KEY(task_id) REFERENCES tasks(task_id),
            FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
        );
        CREATE TABLE IF NOT EXISTS analysis_runs (
            run_id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL,
            trigger TEXT NOT NULL,
            task_ids_json TEXT NOT NULL DEFAULT '[]',
            event_cursor TEXT,
            manager_turn_id TEXT,
            status TEXT NOT NULL DEFAULT 'queued',
            attempts INTEGER NOT NULL DEFAULT 0,
            next_retry_at TEXT,
            error TEXT,
            created_at TEXT NOT NULL,
            sent_at TEXT,
            acknowledged_at TEXT
        );
        CREATE TABLE IF NOT EXISTS agent_sync_outbox (
            event_id TEXT PRIMARY KEY,
            conversation_id TEXT NOT NULL,
            analysis_run_id TEXT,
            payload_json TEXT NOT NULL DEFAULT '{}',
            status TEXT NOT NULL DEFAULT 'queued',
            attempts INTEGER NOT NULL DEFAULT 0,
            next_retry_at TEXT,
            sent_at TEXT,
            acknowledged_at TEXT,
            last_error TEXT,
            FOREIGN KEY(analysis_run_id) REFERENCES analysis_runs(run_id)
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS tasks_fts USING fts5(
            task_id UNINDEXED,
            project_id UNINDEXED,
            content
        );
        """
    )
    migrations = {
        "tasks": {
            "revision": "INTEGER NOT NULL DEFAULT 0",
            "status_source": "TEXT NOT NULL DEFAULT 'agent'",
            "status_reason": "TEXT",
            "last_analyzed_at": "TEXT",
        },
        "agent_conversations": {
            "last_seen_event_id": "TEXT",
            "last_synced_task_revision": "INTEGER NOT NULL DEFAULT 0",
            "analysis_cursor": "TEXT",
        },
        "task_sessions": {
            "runtime_status": "TEXT",
            "observed_at": "TEXT",
            "last_event_id": "TEXT",
            "attempt": "INTEGER NOT NULL DEFAULT 1",
            "parent_session_id": "TEXT",
            "end_reason": "TEXT",
        },
    }
    for table, columns in migrations.items():
        existing = {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}
        for column, definition in columns.items():
            if column not in existing:
                connection.execute(f"ALTER TABLE {table} ADD COLUMN {column} {definition}")
    connection.execute("PRAGMA user_version = 2")
    connection.commit()


def row_json(row: sqlite3.Row | None) -> dict[str, Any] | None:
    return dict(row) if row is not None else None


def sync_task_fts(connection: sqlite3.Connection, task_id: str) -> None:
    row = connection.execute(
        "SELECT task_id, project_id, title, goal, acceptance_criteria, result, next_action FROM tasks WHERE task_id = ?",
        (task_id,),
    ).fetchone()
    if row is None:
        return
    evidence = connection.execute(
        "SELECT summary FROM evidence WHERE task_id = ? ORDER BY verified_at DESC",
        (task_id,),
    ).fetchall()
    content = " ".join(
        value or ""
        for value in [
            row["title"],
            row["goal"],
            row["acceptance_criteria"],
            row["result"],
            row["next_action"],
            *(item["summary"] for item in evidence),
        ]
    )
    connection.execute("DELETE FROM tasks_fts WHERE task_id = ?", (task_id,))
    connection.execute(
        "INSERT INTO tasks_fts(task_id, project_id, content) VALUES (?, ?, ?)",
        (task_id, row["project_id"], content),
    )


def ensure_project(connection: sqlite3.Connection, project_id: str, name: str | None = None) -> None:
    timestamp = now()
    connection.execute(
        """
        INSERT INTO projects(project_id, name, last_seen_at)
        VALUES (?, ?, ?)
        ON CONFLICT(project_id) DO UPDATE SET last_seen_at = excluded.last_seen_at
        """,
        (project_id, name or project_id, timestamp),
    )


def append_event_record(
    connection: sqlite3.Connection,
    *,
    event_type: str,
    source: str,
    task_id: str | None = None,
    session_id: str | None = None,
    payload: dict[str, Any] | None = None,
) -> str:
    event_id = new_id("event")
    connection.execute(
        """
        INSERT INTO events(
            event_id, task_id, session_id, event_type, source,
            payload_json, occurred_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
        (
            event_id,
            task_id,
            session_id,
            event_type,
            source,
            json.dumps(payload or {}, ensure_ascii=False, sort_keys=True),
            now(),
        ),
    )
    return event_id


def cmd_init(args: argparse.Namespace) -> dict[str, Any]:
    with open_db(args.db) as connection:
        ensure_schema(connection)
    return {"status": "ok", "database": str(args.db)}


def cmd_create(args: argparse.Namespace) -> dict[str, Any]:
    task_id = args.task_id or new_id("task")
    timestamp = now()
    acceptance = args.acceptance or []
    with open_db(args.db) as connection:
        ensure_schema(connection)
        ensure_project(connection, args.project_id, args.project_name)
        connection.execute(
            """
            INSERT INTO tasks(
                task_id, project_id, title, goal, status, priority,
                revision, status_source, status_reason, acceptance_criteria,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?)
            """,
            (
                task_id,
                args.project_id,
                args.title,
                args.goal,
                args.status,
                args.priority,
                "agent",
                "创建后等待管家分析" if args.status == "inbox" else "由管家创建",
                json.dumps(acceptance, ensure_ascii=False),
                timestamp,
                timestamp,
            ),
        )
        sync_task_fts(connection, task_id)
        append_event_record(
            connection,
            task_id=task_id,
            event_type="task.created",
            source="task_board.create",
            payload={"project_id": args.project_id, "title": args.title},
        )
        connection.commit()
        row = connection.execute("SELECT * FROM tasks WHERE task_id = ?", (task_id,)).fetchone()
    return {"status": "created", "task": row_json(row)}


def cmd_update(args: argparse.Namespace) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    for name in ("status", "priority", "result", "next_action"):
        value = getattr(args, name)
        if value is not None:
            updates[name] = value
    if args.acceptance is not None:
        updates["acceptance_criteria"] = json.dumps(args.acceptance, ensure_ascii=False)
    if not updates:
        raise ValueError("update requires at least one field")
    if "status" in updates and updates["status"] not in STATUSES:
        raise ValueError(f"invalid status: {updates['status']}")
    with open_db(args.db) as connection:
        ensure_schema(connection)
        current = connection.execute("SELECT * FROM tasks WHERE task_id = ?", (args.task_id,)).fetchone()
        if current is None:
            raise ValueError(f"task not found: {args.task_id}")
        if args.expected_revision is not None and current["revision"] != args.expected_revision:
            raise ValueError(
                f"task revision conflict: expected {args.expected_revision}, current {current['revision']}"
            )

        if updates.get("status") == "completed":
            acceptance = json.loads(updates.get("acceptance_criteria", current["acceptance_criteria"]) or "[]")
            evidence_count = connection.execute(
                "SELECT COUNT(*) FROM evidence WHERE task_id = ?", (args.task_id,)
            ).fetchone()[0]
            if not acceptance or evidence_count < 1:
                raise ValueError("completed requires acceptance criteria and at least one Evidence record")

        timestamp = now()
        updates["revision"] = current["revision"] + 1
        updates["updated_at"] = timestamp
        if "status" in updates:
            updates["status_source"] = args.status_source
            updates["status_reason"] = args.status_reason or f"管家根据证据更新为 {updates['status']}"
            updates["last_analyzed_at"] = timestamp
        if updates.get("status") == "completed":
            updates["completed_at"] = timestamp
        assignments = ", ".join(f"{key} = ?" for key in updates)
        values = list(updates.values()) + [args.task_id, current["revision"]]
        cursor = connection.execute(
            f"UPDATE tasks SET {assignments} WHERE task_id = ? AND revision = ?",
            values,
        )
        if cursor.rowcount != 1:
            raise ValueError("task changed while updating; reload before retrying")
        sync_task_fts(connection, args.task_id)
        append_event_record(
            connection,
            task_id=args.task_id,
            event_type="task.updated",
            source="task_board.update",
            payload={
                "changes": updates,
                "previous_revision": current["revision"],
                "revision": current["revision"] + 1,
            },
        )
        connection.commit()
        row = connection.execute("SELECT * FROM tasks WHERE task_id = ?", (args.task_id,)).fetchone()
    return {"status": "updated", "task": row_json(row)}


def cmd_get(args: argparse.Namespace) -> dict[str, Any]:
    with open_db(args.db, read_only=True) as connection:
        row = connection.execute("SELECT * FROM tasks WHERE task_id = ?", (args.task_id,)).fetchone()
        if row is None:
            raise ValueError(f"task not found: {args.task_id}")
        sessions = connection.execute(
            """
            SELECT s.*, l.relation, l.is_primary
            FROM task_sessions s
            JOIN task_session_links l ON l.session_id = s.session_id
            WHERE l.task_id = ?
            ORDER BY s.last_event_at DESC
            """,
            (args.task_id,),
        ).fetchall()
        evidence = connection.execute(
            "SELECT * FROM evidence WHERE task_id = ? ORDER BY verified_at DESC",
            (args.task_id,),
        ).fetchall()
        events = connection.execute(
            "SELECT * FROM events WHERE task_id = ? ORDER BY occurred_at DESC LIMIT ?",
            (args.task_id, args.event_limit),
        ).fetchall()
    result = row_json(row) or {}
    result["sessions"] = [row_json(item) for item in sessions]
    result["evidence"] = [row_json(item) for item in evidence]
    result["events"] = [row_json(item) for item in events]
    return {"status": "ok", "task": result}


def cmd_list(args: argparse.Namespace) -> dict[str, Any]:
    clauses: list[str] = []
    values: list[Any] = []
    if args.project_id:
        clauses.append("t.project_id = ?")
        values.append(args.project_id)
    if args.status:
        clauses.append("t.status = ?")
        values.append(args.status)
    where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
    with open_db(args.db, read_only=True) as connection:
        rows = connection.execute(
            f"""
            SELECT t.*, p.name AS project_name,
                   (SELECT COUNT(*) FROM task_session_links l WHERE l.task_id = t.task_id) AS session_count
            FROM tasks t JOIN projects p ON p.project_id = t.project_id
            {where}
            ORDER BY t.updated_at DESC LIMIT ?
            """,
            (*values, args.limit),
        ).fetchall()
    return {"status": "ok", "tasks": [row_json(row) for row in rows]}


def cmd_attach_session(args: argparse.Namespace) -> dict[str, Any]:
    timestamp = now()
    with open_db(args.db) as connection:
        ensure_schema(connection)
        ensure_project(connection, args.project_id, args.project_name)
        connection.execute(
            """
            INSERT INTO task_sessions(
                session_id, codex_thread_id, project_id, task_id, role, status,
                runtime_status, observed_at, title, workspace, deep_link,
                summary, started_at, last_event_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET
                codex_thread_id = excluded.codex_thread_id,
                project_id = excluded.project_id,
                task_id = excluded.task_id,
                role = excluded.role,
                status = excluded.status,
                runtime_status = excluded.runtime_status,
                observed_at = excluded.observed_at,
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
                args.status,
                timestamp,
                args.title,
                args.workspace,
                args.deep_link or f"codex://threads/{args.codex_thread_id}",
                args.summary,
                args.started_at or timestamp,
                timestamp,
            ),
        )
        connection.execute(
            """
            INSERT INTO task_session_links(task_id, session_id, relation, is_primary)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(task_id, session_id) DO UPDATE SET
                relation = excluded.relation,
                is_primary = excluded.is_primary
            """,
            (args.task_id, args.session_id, args.relation, int(args.primary)),
        )
        event_id = append_event_record(
            connection,
            task_id=args.task_id,
            session_id=args.session_id,
            event_type="session.attached",
            source="task_board.attach-session",
            payload={"role": args.role, "relation": args.relation},
        )
        connection.execute(
            "UPDATE task_sessions SET last_event_id = ? WHERE session_id = ?",
            (event_id, args.session_id),
        )
        connection.commit()
        row = connection.execute(
            "SELECT * FROM task_sessions WHERE session_id = ?", (args.session_id,)
        ).fetchone()
    return {"status": "attached", "session": row_json(row)}


def cmd_session_transition(args: argparse.Namespace) -> dict[str, Any]:
    """Record a TaskSession lifecycle transition without sending Codex input."""
    timestamp = now()
    with open_db(args.db) as connection:
        ensure_schema(connection)
        current = connection.execute(
            "SELECT * FROM task_sessions WHERE session_id = ?", (args.session_id,)
        ).fetchone()
        if current is None:
            raise ValueError(f"session not found: {args.session_id}")

        action = args.action
        if action == "restart":
            if not args.new_session_id or not args.new_codex_thread_id:
                raise ValueError("restart requires --new-session-id and --new-codex-thread-id")
            old_status = args.status or "cancelled"
            old_event_id = append_event_record(
                connection,
                task_id=current["task_id"],
                session_id=args.session_id,
                event_type="session.ended",
                source="task_board.session-transition",
                payload={"reason": args.end_reason or "restarted", "to": old_status},
            )
            connection.execute(
                """
                UPDATE task_sessions
                SET status = ?, runtime_status = ?, observed_at = ?,
                    ended_at = ?, end_reason = ?, last_event_id = ?
                WHERE session_id = ?
                """,
                (
                    old_status,
                    old_status,
                    timestamp,
                    timestamp,
                    args.end_reason or "restarted",
                    old_event_id,
                    args.session_id,
                ),
            )
            new_attempt = current["attempt"] + 1
            connection.execute(
                """
                INSERT INTO task_sessions(
                    session_id, codex_thread_id, project_id, task_id, role, status,
                    runtime_status, observed_at, attempt, parent_session_id,
                    title, workspace, deep_link, summary, started_at, last_event_at
                ) VALUES (?, ?, ?, ?, ?, 'active', 'active', ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    args.new_session_id,
                    args.new_codex_thread_id,
                    current["project_id"],
                    current["task_id"],
                    args.role or current["role"],
                    timestamp,
                    new_attempt,
                    args.session_id,
                    args.title or current["title"],
                    args.workspace or current["workspace"],
                    args.deep_link or f"codex://threads/{args.new_codex_thread_id}",
                    args.summary or current["summary"],
                    timestamp,
                    timestamp,
                ),
            )
            if current["task_id"]:
                connection.execute(
                    """
                    INSERT INTO task_session_links(task_id, session_id, relation, is_primary)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(task_id, session_id) DO UPDATE SET
                        relation = excluded.relation, is_primary = excluded.is_primary
                    """,
                    (current["task_id"], args.new_session_id, args.relation, int(args.primary)),
                )
            new_event_id = append_event_record(
                connection,
                task_id=current["task_id"],
                session_id=args.new_session_id,
                event_type="session.restarted",
                source="task_board.session-transition",
                payload={
                    "parent_session_id": args.session_id,
                    "attempt": new_attempt,
                    "codex_thread_id": args.new_codex_thread_id,
                },
            )
            connection.execute(
                "UPDATE task_sessions SET last_event_id = ? WHERE session_id = ?",
                (new_event_id, args.new_session_id),
            )
            connection.commit()
            row = connection.execute(
                "SELECT * FROM task_sessions WHERE session_id = ?", (args.new_session_id,)
            ).fetchone()
            return {"status": "restarted", "previous_session_id": args.session_id, "session": row_json(row)}

        target_status = {
            "start": "active",
            "resume": "active",
            "end": args.status or "completed",
        }[action]
        if action == "end" and target_status not in {"completed", "failed", "cancelled", "error"}:
            raise ValueError("end status must be completed, failed, cancelled, or error")
        event_type = {
            "start": "session.started",
            "resume": "session.resumed",
            "end": "session.ended",
        }[action]
        event_id = append_event_record(
            connection,
            task_id=current["task_id"],
            session_id=args.session_id,
            event_type=event_type,
            source="task_board.session-transition",
            payload={"from": current["status"], "to": target_status, "reason": args.end_reason},
        )
        ended_at = timestamp if action == "end" else None
        connection.execute(
            """
            UPDATE task_sessions
            SET status = ?, runtime_status = ?, observed_at = ?,
                ended_at = COALESCE(?, ended_at), end_reason = ?, last_event_id = ?,
                last_event_at = ?
            WHERE session_id = ?
            """,
            (
                target_status,
                target_status,
                timestamp,
                ended_at,
                args.end_reason,
                event_id,
                timestamp,
                args.session_id,
            ),
        )
        connection.commit()
        row = connection.execute(
            "SELECT * FROM task_sessions WHERE session_id = ?", (args.session_id,)
        ).fetchone()
    return {"status": action, "session": row_json(row)}


def cmd_add_evidence(args: argparse.Namespace) -> dict[str, Any]:
    evidence_id = args.evidence_id or new_id("evidence")
    timestamp = args.verified_at or now()
    with open_db(args.db) as connection:
        ensure_schema(connection)
        connection.execute(
            """
            INSERT INTO evidence(
                evidence_id, task_id, session_id, kind, reference,
                summary, verified_at, source
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                evidence_id,
                args.task_id,
                args.session_id,
                args.kind,
                args.reference,
                args.summary,
                timestamp,
                args.source,
            ),
        )
        connection.execute(
            """
            UPDATE tasks
            SET revision = revision + 1, updated_at = ?,
                status_reason = COALESCE(status_reason, '新增验收证据，等待管家复核')
            WHERE task_id = ?
            """,
            (timestamp, args.task_id),
        )
        sync_task_fts(connection, args.task_id)
        append_event_record(
            connection,
            task_id=args.task_id,
            session_id=args.session_id,
            event_type="evidence.added",
            source="task_board.add-evidence",
            payload={"kind": args.kind, "reference": args.reference},
        )
        connection.commit()
        row = connection.execute(
            "SELECT * FROM evidence WHERE evidence_id = ?", (evidence_id,)
        ).fetchone()
    return {"status": "created", "evidence": row_json(row)}


def cmd_append_event(args: argparse.Namespace) -> dict[str, Any]:
    event_id = args.event_id or new_id("event")
    payload = json.loads(args.payload_json)
    with open_db(args.db) as connection:
        ensure_schema(connection)
        connection.execute(
            """
            INSERT INTO events(
                event_id, task_id, session_id, event_type, source,
                payload_json, occurred_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                event_id,
                args.task_id,
                args.session_id,
                args.event_type,
                args.source,
                json.dumps(payload, ensure_ascii=False, sort_keys=True),
                args.occurred_at or now(),
            ),
        )
        if args.session_id:
            connection.execute(
                "UPDATE task_sessions SET last_event_id = ?, last_event_at = ? WHERE session_id = ?",
                (event_id, args.occurred_at or now(), args.session_id),
            )
        connection.commit()
    return {"status": "created", "event_id": event_id}


def cmd_search(args: argparse.Namespace) -> dict[str, Any]:
    with open_db(args.db, read_only=True) as connection:
        rows = connection.execute(
            """
            SELECT t.*, p.name AS project_name
            FROM tasks_fts f
            JOIN tasks t ON t.task_id = f.task_id
            JOIN projects p ON p.project_id = t.project_id
            WHERE tasks_fts MATCH ?
            ORDER BY t.updated_at DESC LIMIT ?
            """,
            (args.query, args.limit),
        ).fetchall()
    return {"status": "ok", "query": args.query, "tasks": [row_json(row) for row in rows]}


def cmd_sync_status(args: argparse.Namespace) -> dict[str, Any]:
    with open_db(args.db, read_only=True) as connection:
        conversation = connection.execute(
            """
            SELECT conversation_id, codex_thread_id, status, last_seen_event_id,
                   last_synced_task_revision, analysis_cursor, last_event_at
            FROM agent_conversations
            WHERE codex_thread_id = ?
            """,
            (args.manager_session_id,),
        ).fetchone()
        runs = connection.execute(
            """
            SELECT run_id, trigger, task_ids_json, event_cursor, manager_turn_id,
                   status, attempts, error, created_at, sent_at, acknowledged_at
            FROM analysis_runs
            WHERE conversation_id = ?
            ORDER BY created_at DESC LIMIT ?
            """,
            (f"manager:{args.manager_session_id}", args.limit),
        ).fetchall()
        outbox = connection.execute(
            """
            SELECT status, COUNT(*) AS count
            FROM agent_sync_outbox
            WHERE conversation_id = ?
            GROUP BY status
            ORDER BY status
            """,
            (f"manager:{args.manager_session_id}",),
        ).fetchall()
    return {
        "status": "ok",
        "conversation": row_json(conversation),
        "analysis_runs": [row_json(row) for row in runs],
        "outbox_counts": [row_json(row) for row in outbox],
    }


def add_db_argument(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--db", type=Path, default=default_db(), help="SQLite database path")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    init = sub.add_parser("init")
    add_db_argument(init)
    init.set_defaults(handler=cmd_init)

    create = sub.add_parser("create")
    add_db_argument(create)
    create.add_argument("--project-id", required=True)
    create.add_argument("--project-name")
    create.add_argument("--title", required=True)
    create.add_argument("--goal", required=True)
    create.add_argument("--task-id")
    create.add_argument("--status", default="inbox", choices=sorted(STATUSES))
    create.add_argument("--priority", default="normal")
    create.add_argument("--acceptance", action="append", default=[])
    create.set_defaults(handler=cmd_create)

    update = sub.add_parser("update")
    add_db_argument(update)
    update.add_argument("task_id")
    update.add_argument("--status", choices=sorted(STATUSES))
    update.add_argument("--status-source", default="agent", choices=["agent", "manager", "runtime", "import", "system"])
    update.add_argument("--status-reason")
    update.add_argument("--expected-revision", type=int)
    update.add_argument("--priority")
    update.add_argument("--result")
    update.add_argument("--next-action")
    update.add_argument("--acceptance", action="append")
    update.set_defaults(handler=cmd_update)

    get = sub.add_parser("get")
    add_db_argument(get)
    get.add_argument("task_id")
    get.add_argument("--event-limit", type=int, default=50)
    get.set_defaults(handler=cmd_get)

    listing = sub.add_parser("list")
    add_db_argument(listing)
    listing.add_argument("--project-id")
    listing.add_argument("--status", choices=sorted(STATUSES))
    listing.add_argument("--limit", type=int, default=100)
    listing.set_defaults(handler=cmd_list)

    attach = sub.add_parser("attach-session")
    add_db_argument(attach)
    attach.add_argument("--task-id", required=True)
    attach.add_argument("--session-id", required=True)
    attach.add_argument("--codex-thread-id", required=True)
    attach.add_argument("--project-id", required=True)
    attach.add_argument("--project-name")
    attach.add_argument("--role", required=True)
    attach.add_argument("--status", default="active")
    attach.add_argument("--title")
    attach.add_argument("--workspace")
    attach.add_argument("--deep-link")
    attach.add_argument("--summary")
    attach.add_argument("--started-at")
    attach.add_argument("--relation", default="execution")
    attach.add_argument("--primary", action="store_true")
    attach.set_defaults(handler=cmd_attach_session)

    transition = sub.add_parser("session-transition")
    add_db_argument(transition)
    transition.add_argument("--session-id", required=True)
    transition.add_argument("--action", required=True, choices=["start", "resume", "restart", "end"])
    transition.add_argument("--status", choices=["completed", "failed", "cancelled", "error"])
    transition.add_argument("--end-reason")
    transition.add_argument("--new-session-id")
    transition.add_argument("--new-codex-thread-id")
    transition.add_argument("--role")
    transition.add_argument("--title")
    transition.add_argument("--workspace")
    transition.add_argument("--deep-link")
    transition.add_argument("--summary")
    transition.add_argument("--relation", default="execution")
    transition.add_argument("--primary", action="store_true")
    transition.set_defaults(handler=cmd_session_transition)

    evidence = sub.add_parser("add-evidence")
    add_db_argument(evidence)
    evidence.add_argument("--task-id", required=True)
    evidence.add_argument("--session-id")
    evidence.add_argument("--kind", required=True)
    evidence.add_argument("--reference")
    evidence.add_argument("--summary", required=True)
    evidence.add_argument("--verified-at")
    evidence.add_argument("--source")
    evidence.add_argument("--evidence-id")
    evidence.set_defaults(handler=cmd_add_evidence)

    event = sub.add_parser("append-event")
    add_db_argument(event)
    event.add_argument("--task-id")
    event.add_argument("--session-id")
    event.add_argument("--event-type", required=True)
    event.add_argument("--source", required=True)
    event.add_argument("--payload-json", default="{}")
    event.add_argument("--occurred-at")
    event.add_argument("--event-id")
    event.set_defaults(handler=cmd_append_event)

    search = sub.add_parser("search")
    add_db_argument(search)
    search.add_argument("query")
    search.add_argument("--limit", type=int, default=50)
    search.set_defaults(handler=cmd_search)

    sync_status = sub.add_parser("sync-status")
    add_db_argument(sync_status)
    sync_status.add_argument("--manager-session-id", required=True)
    sync_status.add_argument("--limit", type=int, default=20)
    sync_status.set_defaults(handler=cmd_sync_status)

    return parser


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        result = args.handler(args)
    except (OSError, sqlite3.Error, ValueError, json.JSONDecodeError) as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2, default=str))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
