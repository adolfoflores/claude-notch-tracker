#!/usr/bin/env python3
"""Uso de las cuentas de Claude y Codex de Maxios Lab, para el notch de la Mac.

Corre en el servidor como servicio de usuario (`usos.service`), escucha en 127.0.0.1 y
Tailscale Serve lo publica en la ruta /usos del servidor (solo tailnet).

Lee cada sesión tal cual está en disco y NUNCA la renueva: renovarla rota el refresh token
y tumbaría la sesión de Claude Code o Codex que la usa. Una sesión vencida se reporta como
tal hasta que esa cuenta se vuelva a usar. Las llaves no salen de aquí: la respuesta solo
trae porcentajes, fechas y montos.

Sin dependencias: `python3 usos.py` (puerto con USOS_PUERTO, 8091 por omisión).
`python3 usos.py --una-vez` imprime el JSON y sale.
"""

import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOME = os.path.expanduser("~")
PUERTO = int(os.environ.get("USOS_PUERTO", "8091"))
CACHE_S = 50  # la app consulta cada 60 s; varias Macs no multiplican las llamadas

CUENTAS = [
    {"id": "ultra", "nombre": "Ultra", "tipo": "claude", "dir": f"{HOME}/.claude"},
    {"id": "secundaria", "nombre": "Secundaria", "tipo": "claude", "dir": f"{HOME}/.claude-secundaria"},
    {"id": "temporal", "nombre": "Temporal", "tipo": "claude", "dir": f"{HOME}/.claude-temporal"},
    {"id": "codex", "nombre": "Codex", "tipo": "codex", "dir": f"{HOME}/.codex"},
]

PLANES = {"max": "Max", "pro": "Pro", "plus": "Plus", "team": "Team", "enterprise": "Enterprise", "free": "Free"}


def _get(url, headers):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def _dinero(minor, exponente=2, moneda="USD"):
    valor = minor / (10 ** exponente)
    simbolo = "$" if moneda in (None, "USD", "MXN") else f"{moneda} "
    return f"{simbolo}{valor:,.2f}"


def leer_claude(c):
    cred = json.load(open(f"{c['dir']}/.credentials.json"))["claudeAiOauth"]
    plan = PLANES.get(cred.get("subscriptionType") or "", cred.get("subscriptionType"))
    if cred.get("expiresAt", 0) / 1000 < time.time():
        return {"plan": plan, "error": "Sesión vencida: se renueva al usar la cuenta"}
    j = _get("https://api.anthropic.com/api/oauth/usage", {
        "Authorization": f"Bearer {cred['accessToken']}",
        "anthropic-beta": "oauth-2025-04-20",
        "User-Agent": "maxioslab-usos",
    })
    limites = []
    for i, l in enumerate(j.get("limits") or []):
        kind = l.get("kind")
        if kind == "session":
            etiqueta = "5 horas"
        elif kind == "weekly_all":
            etiqueta = "Semana"
        else:
            modelo = (((l.get("scope") or {}).get("model") or {}).get("display_name"))
            etiqueta = f"Semana · {modelo}" if modelo else "Semana (parcial)"
        pct = l.get("percent_precise", l.get("percent"))
        limites.append({
            "id": f"{kind}-{i}",
            "etiqueta": etiqueta,
            "usado": None if pct is None else round(pct / 100, 4),
            "reinicia": l.get("resets_at"),
        })
    datos = []
    spend = j.get("spend") or {}
    usado = (spend.get("used") or {})
    tope = (spend.get("limit") or {})
    if usado.get("amount_minor") and tope.get("amount_minor"):
        datos.append({
            "id": "extra",
            "etiqueta": "Uso extra del mes",
            "valor": _dinero(usado["amount_minor"], usado.get("exponent", 2), usado.get("currency")),
            "sub": "de " + _dinero(tope["amount_minor"], tope.get("exponent", 2), tope.get("currency")),
        })
    return {"plan": plan, "limites": limites, "datos": datos}


def leer_codex(c):
    tokens = json.load(open(f"{c['dir']}/auth.json")).get("tokens") or {}
    if not tokens.get("access_token"):
        return {"error": "Codex sin sesión de ChatGPT"}
    j = _get("https://chatgpt.com/backend-api/wham/usage", {
        "Authorization": f"Bearer {tokens['access_token']}",
        "ChatGPT-Account-Id": tokens.get("account_id", ""),
        "User-Agent": "codex-cli",
    })
    limites = []
    rl = j.get("rate_limit") or {}
    for clave, etiqueta in (("primary_window", "5 horas"), ("secondary_window", "Semana")):
        w = rl.get(clave)
        if not w:
            continue
        seg = w.get("limit_window_seconds")
        if seg and seg != 18000 and clave == "primary_window":
            etiqueta = f"{round(seg / 3600)} horas"
        reinicia = w.get("reset_at")
        limites.append({
            "id": clave,
            "etiqueta": etiqueta,
            "usado": round((w.get("used_percent") or 0) / 100, 4),
            "reinicia": datetime.fromtimestamp(reinicia, timezone.utc).isoformat() if reinicia else None,
        })
    datos = []
    credits = j.get("credits") or {}
    if credits.get("has_credits") and credits.get("balance") not in (None, "0"):
        datos.append({"id": "creditos", "etiqueta": "Créditos", "valor": str(credits["balance"]), "sub": None})
    plan = j.get("plan_type")
    return {"plan": PLANES.get(plan or "", plan), "limites": limites, "datos": datos}


def leer(c):
    base = {"id": c["id"], "nombre": c["nombre"], "tipo": c["tipo"], "plan": None,
            "limites": [], "datos": [], "error": None}
    try:
        base.update(leer_claude(c) if c["tipo"] == "claude" else leer_codex(c))
    except FileNotFoundError:
        base["error"] = "Cuenta sin sesión en el servidor"
    except urllib.error.HTTPError as e:
        base["error"] = "Sesión rechazada (401)" if e.code == 401 else f"Error del servicio ({e.code})"
    except Exception as e:  # red caída, JSON raro…
        base["error"] = f"No se pudo leer: {type(e).__name__}"
    return base


_cache = {"en": 0.0, "cuerpo": b""}
_candado = threading.Lock()


def respuesta():
    with _candado:
        if time.time() - _cache["en"] > CACHE_S:
            hilos, resultados = [], [None] * len(CUENTAS)
            for i, c in enumerate(CUENTAS):
                t = threading.Thread(target=lambda i=i, c=c: resultados.__setitem__(i, leer(c)))
                t.start()
                hilos.append(t)
            for t in hilos:
                t.join()
            cuerpo = {"generado": datetime.now(timezone.utc).isoformat(), "cuentas": resultados}
            _cache["cuerpo"] = json.dumps(cuerpo, ensure_ascii=False).encode()
            _cache["en"] = time.time()
        return _cache["cuerpo"]


class Manejador(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?")[0] not in ("/", "/usos", "/usos/"):
            self.send_error(404)
            return
        cuerpo = respuesta()
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    if "--una-vez" in sys.argv:
        print(json.dumps(json.loads(respuesta()), ensure_ascii=False, indent=1))
        sys.exit(0)
    ThreadingHTTPServer(("127.0.0.1", PUERTO), Manejador).serve_forever()
