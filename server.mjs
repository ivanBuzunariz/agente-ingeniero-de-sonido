import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const PORT = Number(process.env.PORT || 3000);
// Escucha solo en localhost por defecto: el visor expone el codigo fuente del
// proyecto y no tiene autenticacion. Usa HOST=0.0.0.0 solo si sabes lo que haces.
const HOST = process.env.HOST || '127.0.0.1';

const ALLOWED_FILES = [
  { id: 'requirements.txt', rel: 'ReaAssist/requirements.txt', lang: 'text', tag: 'Python DSP' },
  { id: 'setup.sh', rel: 'ReaAssist/setup.sh', lang: 'bash', tag: 'Instalador .venv' },
  { id: 'audio_ears.py', rel: 'ReaAssist/audio_ears.py', lang: 'python', tag: 'Oídos < 0.5 s' },
  { id: 'ReaAssistant_Pro.lua', rel: 'ReaAssist/ReaAssistant_Pro.lua', lang: 'lua', tag: 'Lanzador Aislado' },
  { id: 'ProContext.lua', rel: 'ReaAssist/App/Resources/ProContext.lua', lang: 'lua', tag: 'Contexto + Plugins Linux' },
  { id: 'ProEars.lua', rel: 'ReaAssist/App/Resources/ProEars.lua', lang: 'lua', tag: 'Render /dev/shm + Bucle' },
  { id: 'ProTools.lua', rel: 'ReaAssist/App/Resources/ProTools.lua', lang: 'lua', tag: 'MIDI + Vocal + Sidechain' },
  { id: 'System_Prompt_Custom.md', rel: 'ReaAssist/App/Resources/System_Prompt_Custom.md', lang: 'markdown', tag: 'Cerebro Manual Integral' },
];

const FILE_MAP = new Map(ALLOWED_FILES.map((item) => [item.id, item]));

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url || '/', `http://localhost:${PORT}`);

  if (url.pathname === '/api/files') {
    const items = ALLOWED_FILES.map((item) => {
      const full = path.join(__dirname, item.rel);
      let size = 0;
      let lines = 0;
      try {
        const txt = fs.readFileSync(full, 'utf8');
        size = Buffer.byteLength(txt, 'utf8');
        lines = txt.split('\n').length;
      } catch {
        size = 0;
      }
      return { ...item, size, lines };
    });
    return sendJson(res, 200, { ok: true, files: items });
  }

  if (url.pathname === '/api/file') {
    const id = url.searchParams.get('id') || '';
    const entry = FILE_MAP.get(id);
    if (!entry) {
      return sendJson(res, 404, { ok: false, error: 'Archivo no encontrado' });
    }
    const full = path.join(__dirname, entry.rel);
    try {
      const content = fs.readFileSync(full, 'utf8');
      if (url.searchParams.get('download') === '1') {
        res.writeHead(200, {
          'Content-Type': 'text/plain; charset=utf-8',
          'Content-Disposition': `attachment; filename="${path.basename(entry.rel)}"`,
        });
        return res.end(content);
      }
      return sendJson(res, 200, { ok: true, file: entry, content });
    } catch {
      return sendJson(res, 500, { ok: false, error: 'No se pudo leer el archivo' });
    }
  }

  if (url.pathname === '/' || url.pathname === '/index.html') {
    try {
      const html = fs.readFileSync(path.join(__dirname, 'preview.html'), 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      return res.end(html);
    } catch {
      res.writeHead(500, { 'Content-Type': 'text/plain; charset=utf-8' });
      return res.end('Error cargando preview.html');
    }
  }

  res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
  res.end('Not found');
});

server.listen(PORT, HOST, () => {
  console.log(`ReaAssistant Pro Companion escuchando en http://${HOST}:${PORT}`);
});
