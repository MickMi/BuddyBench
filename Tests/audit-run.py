"""Read-only cross-check for a completed, single-turn BuddyBench CSV batch.

The app never executes this development check. It neither opens WorkBuddy
nor emits prompt text, answers, tool parameters or account identifiers.
"""
import argparse
import csv
import json
import re
import sqlite3
import uuid
from pathlib import Path


def check(predicate, problem):
    if not predicate:
        raise SystemExit("FAIL · " + problem)


def content(event):
    data = event.get("content")
    if isinstance(data, str):
        return data
    return "".join(item.get("text", "") for item in data or []
                   if isinstance(item, dict) and item.get("type") in ("input_text", "text", "output_text"))


def normalize_model(label):
    return re.sub(r"[-_\s]+", "", label).lower()


def read_session(root, session, question):
    paths = [p for p in (root / "projects").glob("*/" + str(uuid.UUID(session)) + ".jsonl")
             if p.is_file() and not p.is_symlink() and not p.parent.is_symlink()]
    check(len(paths) == 1, "No unique transcript")
    prompts, replies = [], []
    for line in paths[0].read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        event = json.loads(line)
        provider = event.get("providerData") or {}
        if event.get("isMeta") or provider.get("isMeta") or "__codebuddyAttachedContext" in provider:
            continue
        check(event.get("sessionId", session).lower() == session.lower(), "Mixed sessions")
        kind = event.get("type")
        if kind == "message" and event.get("role") == "user" and provider.get("startsNewUserRequest") is not False:
            text = content(event).strip()
            prompts.append(text[12:-13].strip() if text.startswith("<user_query>") and text.endswith("</user_query>") else text)
        elif kind == "message" and event.get("role") == "assistant":
            reply = re.sub(r"(?is)<(think|thinking|reasoning|analysis|tool_call|function_call)\b[^>]*>.*?(?:</\1\s*>|\Z)", "", content(event))
            if reply.strip():
                replies.append(reply)
        elif kind == "function_call":
            replies.clear()
        elif kind == "acp-terminal-state":
            check(prompts == [question.strip()], "First turn is not the original CSV question")
            check(replies and event.get("stopReason") in ("end_turn", "stop", "completed"), "Incomplete turn")
            return replies[-1], provider.get("turnStats") or {}
    raise SystemExit("FAIL · Missing terminal record")


def peak(spans):
    # A session can have overlapping requests. Count the session once, and
    # process end events before starts at a shared millisecond boundary.
    events = sorted((point, change, key) for a, b, key in spans if b > a
                    for point, change in ((a, 1), (b, -1)))
    active = {}
    maximum = 0
    for _, change, key in events:
        active[key] = active.get(key, 0) + change
        if not active[key]:
            del active[key]
        maximum = max(maximum, len(active))
    return maximum


def audit(args):
    path = Path.home() / "Library/Application Support/BuddyBench/Runs" / (str(args.run_id).upper() + ".json")
    check(path.is_file() and not path.is_symlink(), "Run not found")
    run = json.loads(path.read_text())
    check(uuid.UUID(run["id"]) == args.run_id, "Wrong run")
    with args.csv.open(encoding="utf-8-sig", newline="") as file:
        inputs = list(csv.DictReader(file))
    tasks = run["tasks"]
    check(len(tasks) == len(inputs) and len(tasks) > 0, "Imported row count")
    group = run["verifiedGroupID"]
    group_name = "评测-" + args.run_id.hex[:10].upper()
    root = Path.home() / ".workbuddy"
    db_path = root / "workbuddy.db"
    check(db_path.is_file() and not db_path.is_symlink(), "Local database not found")
    db = sqlite3.connect(db_path.as_uri() + "?mode=ro", uri=True)
    try:
        records = db.execute("""
          SELECT s.id,s.model,s.permission_mode,s.is_background_automation,
                 coalesce(json_extract(s.buddy_binding_json,'$.selection.modeId'),
                          json_extract(s.buddy_binding_json,'$.runtime.industryMode.id')),
                 coalesce(json_extract(s.buddy_binding_json,'$.runtime.industryMode.applicationId'),b.application_id)
            FROM sessions s JOIN spaces p ON p.id=s.space_id AND p.user_id=s.user_id
            LEFT JOIN buddy_snapshots b ON b.snapshot_id=s.buddy_snapshot_id
           WHERE p.id=? AND p.name=? AND s.deleted_at IS NULL AND p.deleted_at=-1
             AND p.status='active' AND nullif(p.primary_folder_path,'') IS NULL
             AND nullif(p.primary_library_node_id,'') IS NULL
             AND NOT EXISTS(SELECT 1 FROM space_folders WHERE space_id=p.id)
             AND NOT EXISTS(SELECT 1 FROM space_library_folders WHERE space_id=p.id)
        """, (group, group_name)).fetchall()
    finally:
        db.close()
    by_id = {row[0].lower(): row[1:] for row in records}
    check(len(by_id) == len(records) == len(inputs), "One independent conversation per original question")
    seen, turns, requests = set(), [], []
    profiles = set()
    for i, (entry, task) in enumerate(zip(inputs, tasks), start=1):
        label = "row %d · " % i
        check(all(task[k].strip() == (entry.get(col) or "").strip() for k, col in
                  (("question", "问题"), ("title", "标题"), ("mode", "工作模式"), ("expected", "参考答案"))),
              label + "CSV fields or order")
        check(task["state"] == "done" and task.get("manual") is False and not task.get("risk"), label + "automatic completion")
        env, result = task["environment"], task["result"]
        sid = str(uuid.UUID(task["session"]))
        check(sid not in seen and sid in by_id and result["session"].lower() == sid, label + "session binding")
        seen.add(sid)
        model, permission, scheduled, mode_id, app_id = by_id[sid]
        profiles.add((model, permission, app_id))
        check(not scheduled and result["groupVerified"] and result["groupName"] == env["group"] == group_name
              and result["groupID"] == env["groupID"] == group, label + "verified ordinary conversation")
        check(mode_id == result["modeID"] and app_id == result["applicationID"] and model == result["configuredModel"]
              and normalize_model(env["model"]) == normalize_model(model) and result["permissionMode"] == permission,
              label + "settings changed")
        check(all(part.strip() in result["mode"].split(" · ") for part in re.split("[·/｜|]",task["mode"]) if part.strip()),
              label + "requested mode")
        check(env["application"] + " · " + env["mode"] == result["mode"], label + "mode did not persist")
        check(result.get("writeSuspected") is False and not any(e.get("writeSuspected") for e in result["events"]),
              label + "unexpected write signal")
        reply, stats = read_session(root, sid, task["question"])
        check(reply.strip() == result["answer"].strip(), label + "answer mismatch or redaction requires manual review")
        start, end = stats["startedAt"], stats["endedAt"]
        check(task["since"] <= start < end and start == result["startedAt"] and end-start == result["totalMs"], label + "time mismatch")
        turns.append((start, end, i))
        models, tools = stats["modelRequests"], stats.get("tools", [])
        check(models and all(r.get("model") == model for r in models), label + "actual model")
        events = result["events"]
        check(sum(e["kind"] == "model" for e in events) == len(models)
              and sum(e["kind"] == "tool" for e in events) == len(tools), label + "event count")
        for step in models:
            a = step["startedAt"]
            requests.append((a, a+step["elapsedMs"], i))
        print("%02d  %.3fs  model=%d  tool=%d  skills=%d  connectors=%d  failedTools=%d" %
              (i, (end-start)/1000, len(models), len(tools), len(result.get("skills", [])),
               len(result.get("connectors", [])), sum(e.get("kind") == "tool" and e.get("status") == "failed" for e in events)))
    check(len(profiles) == 1 and len(seen) == len(tasks), "Settings changed across questions")
    check(peak(turns) <= run.get("limit", 1) and peak(turns) >= args.minimum, "Concurrency outside expected range")
    print("PASS · %d independent turns in one group · peak turns=%d · peak model requests by session=%d" %
          (len(seen), peak(turns), peak(requests)))
    print("First turn to last completion %.3fs · sum of individual durations %.3fs" %
          ((max(b for _, b, _ in turns)-min(a for a, _, _ in turns))/1000, sum(b-a for a,b,_ in turns)/1000))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_id", type=uuid.UUID)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--minimum", type=int, default=1, help="Minimum expected number of overlapping turns")
    audit(parser.parse_args())
