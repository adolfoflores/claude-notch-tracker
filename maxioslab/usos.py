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

CUENTAS = [
    # `config`: el .claude.json del perfil, donde Claude Code deja su última lectura del uso.
    {"id": "ultra", "nombre": "Ultra", "tipo": "claude", "dir": f"{HOME}/.claude",
     "config": f"{HOME}/.claude.json"},
    {"id": "secundaria", "nombre": "Secundaria", "tipo": "claude", "dir": f"{HOME}/.claude-secundaria",
     "config": f"{HOME}/.claude-secundaria/.claude.json"},
    {"id": "temporal", "nombre": "Temporal", "tipo": "claude", "dir": f"{HOME}/.claude-temporal",
     "config": f"{HOME}/.claude-temporal/.claude.json"},
    {"id": "codex", "nombre": "Codex", "tipo": "codex", "dir": f"{HOME}/.codex"},
]

PLANES = {"max": "Max", "pro": "Pro", "plus": "Plus", "team": "Team", "enterprise": "Enterprise", "free": "Free"}


class Aviso(Exception):
    """Un problema conocido de la cuenta, con su mensaje para la tarjeta."""


def _get(url, headers):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def _dinero(minor, exponente=2, moneda="USD"):
    valor = minor / (10 ** exponente)
    simbolo = "$" if moneda in (None, "USD", "MXN") else f"{moneda} "
    return f"{simbolo}{valor:,.2f}"


CACHE_FRESCA_S = 600          # la caché de Claude Code se usa tal cual si tiene menos de esto
ESPERA_429_S = (600, 1200, 1800)
_api = {}                     # por cuenta: {"no_antes": ts, "fallos": n}


def _cache_claude(c):
    """La última lectura que Claude Code guardó del uso (`cachedUsageUtilization`)."""
    try:
        cache = json.load(open(c["config"])).get("cachedUsageUtilization") or {}
    except (OSError, ValueError):
        return None
    if not cache.get("utilization") or not cache.get("fetchedAtMs"):
        return None
    return cache["utilization"], cache["fetchedAtMs"] / 1000


def _mapear_claude(j, plan):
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


def leer_claude(c):
    """(dato, leído_en). Primero la caché de Claude Code, que no gasta consultas; la API de
    Anthropic solo si la caché es vieja, y nunca antes de que pase la espera tras un 429."""
    cred = json.load(open(f"{c['dir']}/.credentials.json"))["claudeAiOauth"]
    plan = PLANES.get(cred.get("subscriptionType") or "", cred.get("subscriptionType"))
    cache = _cache_claude(c)
    if cache and time.time() - cache[1] < CACHE_FRESCA_S:
        return _mapear_claude(cache[0], plan), cache[1]
    api = _api.setdefault(c["id"], {"no_antes": 0.0, "fallos": 0})
    if time.time() < api["no_antes"] or cred.get("expiresAt", 0) / 1000 < time.time():
        if cache:
            return _mapear_claude(cache[0], plan), cache[1]
        if time.time() < api["no_antes"]:
            raise Aviso("Anthropic pidió esperar (429)")
        raise Aviso("Sesión vencida: se renueva al usar la cuenta")
    try:
        j = _get("https://api.anthropic.com/api/oauth/usage", {
            "Authorization": f"Bearer {cred['accessToken']}",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "maxioslab-usos",
        })
    except urllib.error.HTTPError as e:
        if e.code == 429:
            api["fallos"] += 1
            api["no_antes"] = time.time() + ESPERA_429_S[min(api["fallos"], len(ESPERA_429_S)) - 1]
            print(f"{c['id']}: 429, sin consultar la API hasta dentro de "
                  f"{round((api['no_antes'] - time.time()) / 60)} min", flush=True)
            if cache:
                return _mapear_claude(cache[0], plan), cache[1]
        raise
    api["fallos"] = 0
    return _mapear_claude(j, plan), time.time()


def leer_codex(c):
    tokens = json.load(open(f"{c['dir']}/auth.json")).get("tokens") or {}
    if not tokens.get("access_token"):
        raise Aviso("Codex sin sesión de ChatGPT")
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
    return {"plan": PLANES.get(plan or "", plan), "limites": limites, "datos": datos}, time.time()


def leer(c):
    """(dato, leído_en) de la cuenta, o lanza la excepción tal cual."""
    return leer_claude(c) if c["tipo"] == "claude" else leer_codex(c)


# El endpoint de uso de Anthropic da 429 si se le pregunta cada minuto, así que cada cuenta
# se lee por su cuenta y espaciada, y se sirve siempre la última lectura buena.
CADA_S = {"claude": 60, "codex": 120}   # leer la caché de Claude Code no cuesta nada

_estado = {c["id"]: {"bueno": None, "leido_en": None, "error": None, "fallos": 0, "siguiente": 0.0}
           for c in CUENTAS}
_candado = threading.Lock()


def _ciclo(c, desfase):
    time.sleep(desfase)
    st = _estado[c["id"]]
    while True:
        try:
            dato, leido_en = leer(c)
            with _candado:
                st.update(bueno=dato, leido_en=leido_en, error=None, fallos=0)
            espera = CADA_S[c["tipo"]]
        except Exception as e:
            if isinstance(e, Aviso):
                msg = str(e)
            elif isinstance(e, FileNotFoundError):
                msg = "Cuenta sin sesión en el servidor"
            elif isinstance(e, urllib.error.HTTPError):
                msg = {401: "Sesión rechazada (401)", 429: "Anthropic pidió esperar (429)"}.get(
                    e.code, f"Error del servicio ({e.code})")
            else:
                msg = f"No se pudo leer: {type(e).__name__}"
            with _candado:
                st["fallos"] += 1
                st["error"] = msg
            print(f"{c['id']}: {msg}", flush=True)
            espera = 120
        time.sleep(espera)


def respuesta():
    cuentas = []
    with _candado:
        for c in CUENTAS:
            st = _estado[c["id"]]
            cuenta = {"id": c["id"], "nombre": c["nombre"], "tipo": c["tipo"], "plan": None,
                      "limites": [], "datos": [], "error": None, "aviso": None, "leido_en": None}
            if st["bueno"]:
                # Lo último que se leyó bien, aunque la lectura más reciente haya fallado.
                cuenta.update(st["bueno"])
                cuenta["leido_en"] = datetime.fromtimestamp(st["leido_en"], timezone.utc).isoformat()
                cuenta["aviso"] = st["error"]
            else:
                cuenta["error"] = st["error"] or "Leyendo…"
            cuentas.append(cuenta)
    cuerpo = {"generado": datetime.now(timezone.utc).isoformat(), "cuentas": cuentas}
    return json.dumps(cuerpo, ensure_ascii=False).encode()


def arrancar():
    for i, c in enumerate(CUENTAS):
        threading.Thread(target=_ciclo, args=(c, i * 20), daemon=True).start()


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
        for c in CUENTAS:
            try:
                dato, leido_en = leer(c)
                print(c["id"], round(time.time() - leido_en), "s", json.dumps(dato, ensure_ascii=False)[:120])
            except Exception as e:
                print(c["id"], "error:", e)
        sys.exit(0)
    arrancar()
    ThreadingHTTPServer(("127.0.0.1", PUERTO), Manejador).serve_forever()
