"""Gestión de 1of1 en Google Play vía la Android Publisher API (v3).

Corre en GitHub Actions (workflow "Play manage"), que le pasa la clave de la
cuenta de servicio por la variable PLAY_SERVICE_ACCOUNT_JSON. También corre
local si exportás esa variable, pero la clave no debería quedar en disco.

Comandos:
  status                               canales y versiones actuales
  promote  --from internal --to beta   copia la última versión de un canal a otro
           [--fraction 0.1]            (con fraction queda como lanzamiento gradual)
  rollout  --track production --fraction 0.5    cambia el % de un gradual
  rollout  --track production --complete        lo lleva al 100 %
  rollout  --track production --halt            lo frena
  reviews  [--max 20]                  reseñas recientes (Play solo da las de 7 días)
  reply    --review-id ID --text "..."  responde una reseña
  listing  [--lang es-419]             muestra la ficha
  listing  --lang es-419 [--title ..] [--short ..] [--full ..]   la edita
  screenshots [--replace a.png b.png ..]   lista o reemplaza las capturas de teléfono

Cada cambio se hace dentro de un "edit" de Play que se confirma al final; si
algo falla en el medio, el edit se descarta y no queda nada a medias.
"""

import argparse
import json
import os
import sys

import requests
from google.auth.transport.requests import Request
from google.oauth2 import service_account

PACKAGE = "com.buschfranco.oneofone"
BASE = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE}"
UPLOAD = BASE.replace("googleapis.com/", "googleapis.com/upload/", 1)
SCOPES = ["https://www.googleapis.com/auth/androidpublisher"]


class Play:
    def __init__(self):
        raw = os.environ.get("PLAY_SERVICE_ACCOUNT_JSON")
        if not raw:
            sys.exit("Falta PLAY_SERVICE_ACCOUNT_JSON")
        creds = service_account.Credentials.from_service_account_info(
            json.loads(raw), scopes=SCOPES
        )
        creds.refresh(Request())
        self.s = requests.Session()
        self.s.headers["Authorization"] = f"Bearer {creds.token}"

    def call(self, method, path, **kw):
        r = self.s.request(method, BASE + path, timeout=60, **kw)
        if r.status_code >= 400:
            sys.exit(f"Error {r.status_code} en {method} {path}:\n{r.text}")
        return r.json() if r.text else {}

    # --- edits -------------------------------------------------------------
    def edit(self, fn, commit=True):
        eid = self.call("POST", "/edits")["id"]
        try:
            out = fn(eid)
            if commit:
                self.call("POST", f"/edits/{eid}:commit")
            else:
                self.call("DELETE", f"/edits/{eid}")
            return out
        except SystemExit:
            self.s.delete(f"{BASE}/edits/{eid}", timeout=30)
            raise


def fmt_release(r):
    codes = ",".join(r.get("versionCodes", [])) or "-"
    frac = f" {float(r['userFraction']) * 100:g}%" if "userFraction" in r else ""
    return f"{r.get('name', '?')} [{codes}] {r.get('status')}{frac}"


def cmd_status(p, a):
    def run(eid):
        for t in p.call("GET", f"/edits/{eid}/tracks").get("tracks", []):
            rels = t.get("releases", [])
            print(f"{t['track']}:")
            for r in rels or [{"name": "(vacío)", "status": ""}]:
                print("   " + fmt_release(r))
    p.edit(run, commit=False)


def cmd_certs(p, a):
    """Huella SHA-256 con la que Google firma la app (para APP_CERTS del backend)."""
    seen = set()
    for g in p.call("GET", f"/generatedApks/{a.version}").get("generatedApks", []):
        h = g.get("certificateSha256Hash")
        if h:
            seen.add(h)
    print("\n".join(sorted(seen)) or "(sin huellas)")


def cmd_promote(p, a):
    def run(eid):
        src = p.call("GET", f"/edits/{eid}/tracks/{a.src}")
        rels = [r for r in src.get("releases", []) if r.get("versionCodes")]
        if not rels:
            sys.exit(f"El canal {a.src} no tiene versiones")
        best = max(rels, key=lambda r: max(int(c) for c in r["versionCodes"]))
        new = {k: best[k] for k in ("name", "versionCodes", "releaseNotes") if k in best}
        if a.fraction:
            new["status"] = "inProgress"
            new["userFraction"] = a.fraction
        else:
            new["status"] = "completed"
        p.call("PUT", f"/edits/{eid}/tracks/{a.dst}", json={"track": a.dst, "releases": [new]})
        print(f"{a.src} -> {a.dst}: {fmt_release(new)}")
    p.edit(run)


def cmd_rollout(p, a):
    def run(eid):
        t = p.call("GET", f"/edits/{eid}/tracks/{a.track}")
        rels = t.get("releases", [])
        cur = next((r for r in rels if r.get("status") in ("inProgress", "halted")), None)
        if not cur:
            sys.exit(f"No hay lanzamiento gradual en {a.track}")
        if a.complete:
            cur["status"] = "completed"
            cur.pop("userFraction", None)
        elif a.halt:
            cur["status"] = "halted"
        else:
            cur["status"] = "inProgress"
            cur["userFraction"] = a.fraction
        # Al completar, la versión vieja que seguía al 100 % sobra.
        keep = [cur] if a.complete else rels
        p.call("PUT", f"/edits/{eid}/tracks/{a.track}", json={"track": a.track, "releases": keep})
        print(f"{a.track}: {fmt_release(cur)}")
    p.edit(run)


def cmd_reviews(p, a):
    data = p.call("GET", "/reviews", params={"maxResults": a.max})
    for rv in data.get("reviews", []):
        c = rv["comments"][0]["userComment"]
        replied = any("developerComment" in x for x in rv["comments"])
        print(f"[{rv['reviewId']}] {c.get('starRating')}★ {rv.get('authorName', '')}"
              f" v{c.get('appVersionName', '?')}{' (respondida)' if replied else ''}")
        print("   " + c.get("text", "").strip().replace("\n", " "))
    if not data.get("reviews"):
        print("Sin reseñas en los últimos 7 días")


def cmd_reply(p, a):
    p.call("POST", f"/reviews/{a.review_id}:reply", json={"replyText": a.text})
    print("Respuesta publicada")


def cmd_listing(p, a):
    changes = {k: v for k, v in
               {"title": a.title, "shortDescription": a.short, "fullDescription": a.full}.items()
               if v}

    def run(eid):
        cur = p.call("GET", f"/edits/{eid}/listings/{a.lang}")
        if changes:
            cur.update(changes)
            p.call("PUT", f"/edits/{eid}/listings/{a.lang}", json=cur)
            print("Ficha actualizada:")
        print(json.dumps(cur, ensure_ascii=False, indent=2))
    p.edit(run, commit=bool(changes))


def cmd_screenshots(p, a):
    """Lista las capturas de teléfono de la ficha o las reemplaza (todo en un
    solo edit: si algo falla no se confirma y quedan las que estaban)."""
    def run(eid):
        ruta = f"/edits/{eid}/listings/{a.lang}/phoneScreenshots"
        print("Ahora:", len(p.call("GET", ruta).get("images", [])), "capturas")
        if not a.replace:
            return
        p.call("DELETE", ruta)
        for archivo in a.replace:
            with open(archivo, "rb") as f:
                r = p.s.post(f"{UPLOAD}{ruta}", params={"uploadType": "media"},
                             data=f.read(), headers={"Content-Type": "image/png"},
                             timeout=120)
            if not r.ok:
                raise SystemExit(f"{archivo}: {r.status_code} {r.text}")
            print("Subida:", archivo)
        print("Quedan:", len(p.call("GET", ruta).get("images", [])), "capturas")
    p.edit(run, commit=bool(a.replace))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    s = sub.add_parser("certs")
    s.add_argument("--version", type=int, required=True)
    s = sub.add_parser("promote")
    s.add_argument("--from", dest="src", required=True)
    s.add_argument("--to", dest="dst", required=True)
    s.add_argument("--fraction", type=float)
    s = sub.add_parser("rollout")
    s.add_argument("--track", default="production")
    g = s.add_mutually_exclusive_group(required=True)
    g.add_argument("--fraction", type=float)
    g.add_argument("--complete", action="store_true")
    g.add_argument("--halt", action="store_true")
    s = sub.add_parser("reviews")
    s.add_argument("--max", type=int, default=20)
    s = sub.add_parser("reply")
    s.add_argument("--review-id", required=True)
    s.add_argument("--text", required=True)
    s = sub.add_parser("listing")
    s.add_argument("--lang", default="es-419")
    s.add_argument("--title")
    s.add_argument("--short")
    s.add_argument("--full")
    s = sub.add_parser("screenshots")
    s.add_argument("--lang", default="es-419")
    s.add_argument("--replace", nargs="+", metavar="PNG")
    a = ap.parse_args()
    if getattr(a, "fraction", None) is not None and not 0 < a.fraction < 1:
        sys.exit("--fraction va entre 0 y 1 (ej. 0.2 = 20 %)")
    globals()[f"cmd_{a.cmd}"](Play(), a)


if __name__ == "__main__":
    main()
