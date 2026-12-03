# ReaAssistant Pro

**Fork de [ReaAssist](https://github.com/michaelbriggsaudio/mbriggs-reaper) orientado a producción musical completa dentro de REAPER (Linux): composición MIDI, edición vocal, mezcla Top-Down y mastering con los plugins reales del DAW.**

> Este repositorio es un **fork** de ReaAssist, creado por [Michael Briggs](https://michaelbriggs.audio).
> Todo el crédito del motor original, la interfaz, el runtime de código y el sandbox es suyo.
> Este fork añade una capa de producción musical sobre esa base. Lee la sección
> [Créditos y licencia](#créditos-y-licencia) antes de redistribuir nada.

---

## Qué es

ReaAssist es un asistente de REAPER que lee el estado real del proyecto, genera Lua/JSFX
y configura plugins a partir de instrucciones en lenguaje natural. La versión original está
pensada como herramienta de *workflow* y automatización.

Este fork convierte esa base en un **agente de producción musical** que:

- Compone y escribe MIDI (batería, bajo, acordes, arpegios, melodías) respetando teoría musical.
- Diseña sonidos desde los parámetros del sintetizador, no desde presets.
- Edita audio vocal (silencios, respiraciones, clip gain).
- Mezcla con flujo Top-Down y cadena de Master (Clipper + Limitador).
- Audita el resultado con mediciones reales de audio y corrige en bucle.

## Qué añade este fork

| Área | Archivo | Aporte |
|---|---|---|
| Lanzador aislado | `ReaAssist/ReaAssistant_Pro.lua` | Entrada propia, configuración separada (`reaassistant_pro`) y auto-actualizaciones de upstream desactivadas. |
| Contexto real | `ReaAssist/App/Resources/ProContext.lua` | Estado del proyecto + detección de los plugins VST3/LV2/CLAP realmente instalados en Linux. |
| Oídos | `ReaAssist/ProEars.lua` + `ReaAssist/audio_ears.py` | Render silencioso a `/dev/shm` y análisis en < 0.5 s: LUFS, True Peak, crest factor, fase, mono, 7 bandas y flags de diagnóstico. |
| Producción | `ReaAssist/App/Resources/ProTools.lua` | Composición MIDI, buses, diseño de sintes, sidechain, cadena vocal, mezcla y mastering. |
| Cerebro | `ReaAssist/App/Resources/System_Prompt_Custom.md` | Protocolo de decisión músico + ingeniero y método de Equilibrio Frecuencial. |
| Samples | `ReaAssist/audio_samples.py` | Generación opcional de samples con Google Lyria (requiere `GEMINI_API_KEY`). |
| Instalador | `ReaAssist/setup.sh` | Crea `.venv`, instala dependencias DSP y ejecuta una autoprueba. |
| Visor local | `server.mjs` + `preview.html` | Servidor local para leer/descargar los archivos clave del proyecto. |

## Requisitos

- **REAPER 7.0+** en Linux (x86_64 o arm64).
- **ReaImGui** (vía ReaPack, repositorio *ReaTeam Extensions*).
- **Python 3.10+** con `python3-venv` y `libsndfile1`.
- Una API key de un proveedor soportado (Anthropic, OpenAI, Google/Gemini, DeepSeek) o un endpoint local compatible con OpenAI.
- Los plugins que quieras usar instalados en el sistema. El agente detecta los disponibles y elige entre ellos; consulta `ReaAssist/App/Resources/Plugin_Pack.md`.

## Instalación

### Automática (recomendada)

```bash
./install.sh            # copia el paquete y crea el .venv
./install.sh --no-venv  # solo copia; el entorno Python lo creas después
```

El instalador copia `ReaAssist/` a `~/.config/REAPER/Scripts/ReaAssistant_Pro/`,
siembra el motor nativo desde `Helper-Engine/1.0.4` (evita la descarga del primer
arranque) y ejecuta `setup.sh`. Conserva `Data/`, `.venv/` y `Recovery/` de una
instalación previa. Si tu REAPER usa otra ruta:

```bash
REAPER_RESOURCE=/ruta/a/REAPER ./install.sh
```

Para desinstalar:

```bash
./uninstall.sh
```

### Manual

1. Copia la carpeta `ReaAssist/` completa a `~/.config/REAPER/Scripts/ReaAssistant_Pro/`.
2. Instala el entorno Python:

   ```bash
   cd ReaAssist
   ./setup.sh
   ```

   El script crea `.venv/`, instala `requirements.txt` y verifica `audio_ears.py` con un WAV de prueba.

3. Reinicia REAPER. El instalador añade un bloque a `Scripts/__startup.lua` que registra
   las acciones automáticamente; en la lista de acciones aparecerán
   `Script: ReaAssistant_Pro.lua` y `Script: Migrate_From_Upstream.lua`.
   Si vienes de ReaAssist y quieres reutilizar tu clave, ejecuta primero
   `Migrate_From_Upstream.lua`.
4. Al primer arranque, configura tu proveedor y modelo en *Settings* (o pega tu API key).
5. (Opcional) Abre el visor local:

   ```bash
   npm start   # http://127.0.0.1:3000
   ```

## Estructura

```
ReaAssist/
├── ReaAssistant_Pro.lua        # Lanzador de este fork
├── setup.sh                    # Instalador del entorno Python
├── requirements.txt
├── audio_ears.py               # Análisis espectral / LUFS / fase
├── audio_samples.py            # Google Lyria (opcional)
├── App/                        # Motor ReaAssist (upstream)
│   ├── ReaAssist.lua
│   └── Resources/
│       ├── ProContext.lua      # Contexto + plugins Linux
│       ├── ProEars.lua         # Render + bucle de verificación
│       ├── ProTools.lua        # Producción / mezcla / mastering
│       └── System_Prompt_Custom.md
└── Data/                       # Estado de usuario (ignorado por git)
Helper-Engine/                  # Binarios del motor, de upstream
server.mjs, preview.html        # Visor local
```

## Cómo funciona el bucle de producción

1. **Contexto**: el agente recibe `PRO_CONTEXT_JSON` (BPM, pistas, FX, parámetros, plugins instalados).
2. **Oídos**: al pulsar *Analizar Audio* (o al pedir verificación) se renderiza a `/dev/shm/reaper_analysis.wav` y `audio_ears.py` devuelve `AUDIO_EARS_JSON`.
3. **Decisión**: el prompt aplica el doble criterio músico/ingeniero y genera un script Lua con `ProTools.*`.
4. **Ejecución**: el script corre en el sandbox de ReaAssist.
5. **Auditoría**: `ProTools.request_verification(...)` vuelve a medir y compara antes/después (máximo 3 ciclos).

## Tests

Los tests cubren las funciones puras de `ProTools` (teoría musical, voice leading,
búsqueda de pistas) con un mock de la API de REAPER:

```bash
lua tests/test_protools.lua
```

El CI (`.github/workflows/ci.yml`) ejecuta además `luac -p` sobre todos los `.lua`,
`node --check`, `py_compile` y `shellcheck`.

## Seguridad

- El visor local escucha en `127.0.0.1` por defecto. `HOST=0.0.0.0` lo expone a la red sin autenticación.
- Los scripts Lua generados por el modelo corren en el sandbox de ReaAssist. Aun así, revisa
  cualquier script que toque archivos o rutas antes de ejecutarlo.
- Las claves de API se guardan en el ExtState de REAPER. `generate_sample` las pasa al proceso
  de Python por línea de comandos; en un equipo multiusuario eso puede ser visible en `ps`.
  Si te preocupa, usa un proveedor local o un usuario dedicado.
- `ProEars` lanza Python con `ExecProcess` y comillas simples; los argumentos se escapan.

## Estado y limitaciones

- Enfocado a **Linux**; `/dev/shm` y la detección de plugins usan rutas de Linux.
- Depende de la versión de ReaAssist incluida en `App/`; al actualizar upstream hay que revisar los `Pro*.lua`.
- La calidad depende de los plugins instalados y del modelo de IA configurado.
- `Helper-Engine/` son binarios de upstream: no se modifican ni se re-versionan en este fork.

## Créditos y licencia

- **ReaAssist**: © 2026 Michael Briggs. Todos los derechos reservados.
  El uso, la modificación local y la distribución se rigen por `ReaAssist/App/LICENSE.txt`.
  La licencia **prohíbe redistribuir, reempaquetar o presentar el software (modificado o no) como propio**
  sin permiso escrito. Mantén este fork con atribución visible y no lo presentes como un producto independiente.
- Componentes de terceros (ReEQ, curl, OpenSSL, js_ReaScriptAPI, SWELL, SDK de REAPER, bundle de CAs):
  ver los avisos incluidos en `ReaAssist/App/LICENSE.txt`.
- Los binarios de `Helper-Engine/` pertenecen a la distribución original de ReaAssist.

## Enlaces

- Upstream: [michaelbriggsaudio/mbriggs-reaper](https://github.com/michaelbriggsaudio/mbriggs-reaper)
- Web de ReaAssist: [reaassist.app](https://reaassist.app)
- Autor original: [michaelbriggs.audio](https://michaelbriggs.audio)
- Este fork: [ivanBuzunariz/agente-ingeniero-de-sonido](https://github.com/ivanBuzunariz/agente-ingeniero-de-sonido)
