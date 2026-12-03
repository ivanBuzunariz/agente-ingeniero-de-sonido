#!/usr/bin/env python3
"""
audio_samples.py — Generador de samples/stems musicales con Google Lyria (Gemini API)
para ReaAssistant Pro (Linux + REAPER).

Uso:
  python audio_samples.py --prompt "dusty jazz rhodes loop, 87 bpm, C minor, vinyl warmth" \
                          --out "/ruta/sample.mp3" [--model lyria-3-clip-preview]

Lee la API key desde la variable de entorno GEMINI_API_KEY (o GOOGLE_API_KEY).
Devuelve JSON puro por stdout:
  {"ok": true, "path": "...", "model": "...", "bytes": 123456}
"""

import argparse
import base64
import json
import os
import sys
import time


def emit(payload: dict, code: int = 0) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()
    sys.exit(code)


def read_api_key() -> str:
    for var in ("GEMINI_API_KEY", "GOOGLE_API_KEY"):
        val = (os.environ.get(var) or "").strip()
        if val:
            return val
    return ""


def main() -> None:
    parser = argparse.ArgumentParser(description="Generador de samples musicales con Google Lyria")
    parser.add_argument("--prompt", required=True, help="Descripcion musical del sample/stem")
    parser.add_argument("--out", required=True, help="Ruta de salida del archivo de audio (.mp3/.wav)")
    parser.add_argument(
        "--model",
        default="lyria-3-clip-preview",
        help="Modelo Lyria (por defecto: lyria-3-clip-preview; alternativa: lyria-3.5)",
    )
    args = parser.parse_args()

    api_key = read_api_key()
    if not api_key:
        emit({"ok": False, "error": "Falta GEMINI_API_KEY para generar samples con Lyria."}, 1)

    try:
        from google import genai
    except Exception as exc:
        emit(
            {
                "ok": False,
                "error": f"No se pudo importar google-genai ({exc}). Ejecuta ReaAssist/setup.sh.",
            },
            1,
        )

    out_path = os.path.abspath(args.out)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)

    client = genai.Client(api_key=api_key)
    models_to_try = [args.model]
    for fallback in ("lyria-3-clip-preview", "lyria-3.5"):
        if fallback not in models_to_try:
            models_to_try.append(fallback)

    last_err = None
    t0 = time.time()
    for model_id in models_to_try:
        try:
            interaction = client.interactions.create(
                model=model_id,
                input=args.prompt,
            )
            audio_obj = getattr(interaction, "output_audio", None)
            if not audio_obj or not getattr(audio_obj, "data", None):
                # Algunos formatos devuelven outputs[] con partes de audio
                outputs = getattr(interaction, "outputs", None) or []
                for part in outputs:
                    data = getattr(part, "data", None)
                    mime = str(getattr(part, "mime_type", "") or "").lower()
                    if data and ("audio" in mime or mime == ""):
                        audio_obj = part
                        break

            if not audio_obj or not getattr(audio_obj, "data", None):
                last_err = f"Modelo {model_id} no devolvio audio."
                continue

            raw = audio_obj.data
            if isinstance(raw, str):
                audio_bytes = base64.b64decode(raw)
            else:
                audio_bytes = bytes(raw)

            with open(out_path, "wb") as f:
                f.write(audio_bytes)

            emit(
                {
                    "ok": True,
                    "path": out_path,
                    "model": model_id,
                    "bytes": len(audio_bytes),
                    "elapsed_sec": round(time.time() - t0, 2),
                },
                0,
            )
        except Exception as exc:
            last_err = f"{model_id}: {exc}"

    emit(
        {
            "ok": False,
            "error": f"No se pudo generar audio con Lyria ({last_err}). "
            "Verifica que tu cuenta de Gemini API tenga acceso a Lyria o usa instrumentos VSTi.",
        },
        1,
    )


if __name__ == "__main__":
    main()
