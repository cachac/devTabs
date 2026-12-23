#!/usr/bin/env python3
"""Resume la bitácora de actividad de devTabs: qué se usa, qué se deshace enseguida, qué se recoloca siempre y qué falló al restaurar."""
import argparse
import json
import pathlib
from collections import Counter
from datetime import date, datetime, timedelta

USER = {"atajo", "mouse", "menú"}
PLACING = {"mover", "mover o cambiar tamaño", "flotar", "reordenar pestaña"}
UNDO_SECONDS = 15
CORRECTION_SECONDS = 60


def load(folder, days):
    first = (date.today() - timedelta(days=days - 1)).isoformat()
    events, broken = [], 0
    for path in sorted(folder.glob("actividad-*.jsonl")):
        if path.stem.removeprefix("actividad-") < first:
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            try:
                event = json.loads(line)
                event["when"] = datetime.fromisoformat(event["time"].replace("Z", "+00:00"))
                events.append(event)
            except (ValueError, KeyError):
                broken += 1
    events.sort(key=lambda e: e["when"])
    return events, broken


def undone(events):
    """Acciones del usuario que otra acción suya revirtió: el workspace volvió a estar como antes de la primera."""
    found = []
    acted = [e for e in events if e["source"] in USER and e.get("changes")]
    for i, event in enumerate(acted):
        for later in acted[i + 1:]:
            if (later["when"] - event["when"]).total_seconds() > UNDO_SECONDS:
                break
            if any(later["changes"].get(w, {}).get("after") == c["before"] for w, c in event["changes"].items()):
                found.append((event, later))
                break
    return found


def corrected(events):
    """Ventanas que devTabs acomodó solo y el usuario movió poco después."""
    placed, found = {}, []
    for event in events:
        window = event.get("window")
        if event["source"] in USER and event["action"] in PLACING and event.get("changes") and window:
            start = placed.pop(window["id"], None)
            if start and (event["when"] - start).total_seconds() <= CORRECTION_SECONDS:
                found.append((window, event["action"]))
        elif event["action"] == "revisión":
            for new in event.get("appeared", []):
                placed[new["id"]] = event["when"]
    return found


def section(title, rows, empty="nada"):
    print(f"\n{title}")
    for row in rows or [empty]:
        print(f"  {row}")


def local(event):
    return event["when"].astimezone().strftime("%d/%m %H:%M:%S")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dias", type=int, default=7, help="cuántos días mirar, contando hoy (7)")
    parser.add_argument("--carpeta", type=pathlib.Path, default=pathlib.Path.home() / "Library/Logs/devTabs")
    args = parser.parse_args()
    events, broken = load(args.carpeta, args.dias)
    if not events:
        print(f"No hay actividad registrada en {args.carpeta}")
        return
    print(f"{len(events)} sucesos, del {local(events[0])} al {local(events[-1])}" + (f" ({broken} líneas ilegibles)" if broken else ""))

    used = Counter((e["action"], e["source"]) for e in events if e["source"] in USER)
    section("Lo que usaste", [f"{n:5}  {action} ({source})" for (action, source), n in used.most_common()])

    idle = Counter(e["action"] for e in events if e["source"] == "atajo" and e["action"] not in ("enfocar", "zoom") and not e.get("changes"))
    section("Atajos que no cambiaron nada", [f"{n:5}  {action}" for action, n in idle.most_common()])

    pairs = Counter(f"{a['action']} → {b['action']}" for a, b in undone(events))
    section(f"Deshecho en menos de {UNDO_SECONDS} s", [f"{n:5}  {pair}" for pair, n in pairs.most_common()])

    fixes = Counter(f"{w['app']}: {action}" for w, action in corrected(events))
    section(f"Ventanas nuevas que recolocaste en menos de {CORRECTION_SECONDS} s", [f"{n:5}  {fix}" for fix, n in fixes.most_common()])

    moved = Counter(e["window"]["app"] for e in events
                    if e["source"] in USER and e["action"] in PLACING and e.get("changes") and e.get("window"))
    section("Apps que más recolocás", [f"{n:5}  {app}" for app, n in moved.most_common(10)])

    restored = [e for e in events if e["action"] == "restaurar"]
    lost = [e for e in events if e["action"] == "sin lugar guardado"]
    rows = [f"{len(restored)} ventanas volvieron a su lugar, {len(lost)} no encontraron uno"] if restored or lost else []
    rows += [f"{local(e)}  sin lugar: {e['window']['app']} «{e['window']['title']}» en {e.get('workspace', '?')}" for e in lost]
    problems = ("no se pudo llevar", "descartado con", "restauración:")
    rows += [f"{local(e)}  {e['detail']['mensaje']}" for e in events
             if e["action"] == "log" and any(p in e["detail"]["mensaje"] for p in problems)]
    section("Restauraciones", rows)


if __name__ == "__main__":
    main()
