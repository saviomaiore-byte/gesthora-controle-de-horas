const input = document.querySelector('#token');
const status = document.querySelector('#status');
const scene = document.querySelector('#clockScene');
const fields = {
  connected: document.querySelector('#connected'),
  lastSync: document.querySelector('#lastSync'),
  pending: document.querySelector('#pending'),
  browser: document.querySelector('#browser'),
  device: document.querySelector('#device'),
  version: document.querySelector('#version')
};

function browserName() {
  if (navigator.userAgent.includes('Edg/')) return 'Microsoft Edge';
  if (navigator.userAgent.includes('Chrome/')) return 'Google Chrome';
  return 'Navegador Chromium';
}

function formatDate(value) {
  if (!value) return 'Ainda não registrada';
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime())
    ? 'Ainda não registrada'
    : new Intl.DateTimeFormat('pt-BR', { dateStyle: 'short', timeStyle: 'medium' }).format(parsed);
}

async function refreshStatus() {
  fields.browser.textContent = browserName();
  fields.version.textContent = chrome.runtime.getManifest().version;
  fields.connected.textContent = 'Verificando…';
  fields.connected.className = '';
  try {
    const result = await chrome.runtime.sendMessage({ type: 'verify-connection' });
    fields.pending.textContent = `${result?.pending || 0} evento(s)`;
    fields.lastSync.textContent = formatDate(result?.lastSyncAt);
    fields.device.textContent = result?.device || 'Não identificado';
    fields.connected.textContent = result?.ok ? 'Conectado ✓' : 'Indisponível';
    fields.connected.className = result?.ok ? 'ok' : 'warn';
    fields.pending.className = result?.pending ? 'warn' : 'ok';
    return result;
  } catch {
    fields.connected.textContent = 'Indisponível';
    fields.connected.className = 'warn';
    return null;
  }
}

chrome.storage.local.get('pairingToken').then(({ pairingToken = '' }) => {
  input.value = pairingToken;
});

document.querySelector('#refresh').addEventListener('click', refreshStatus);

document.querySelector('#save').addEventListener('click', async () => {
  const pairingToken = input.value.trim();
  if (!pairingToken) {
    status.textContent = 'Informe o código de conexão.';
    return;
  }
  await chrome.storage.local.set({ pairingToken });
  status.textContent = 'Verificando conexão...';
  const result = await refreshStatus();
  if (result?.ok) {
    status.textContent = 'Conectado ao agente local. A fila está sincronizada.';
  } else if (result?.pending) {
    status.textContent = `Agente indisponível. ${result.pending} evento(s) protegido(s) na fila local.`;
  } else {
    status.textContent = 'Código salvo, mas o agente local não respondeu.';
  }
});

refreshStatus();

function startClockScene(canvas) {
  if (!canvas) return;
  const context = canvas.getContext('2d');
  const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const lowPower = (navigator.hardwareConcurrency || 4) <= 2;
  let width = 0, height = 0, frame = 0;

  function resize() {
    const ratio = Math.min(devicePixelRatio || 1, 2);
    width = canvas.clientWidth;
    height = canvas.clientHeight;
    canvas.width = Math.round(width * ratio);
    canvas.height = Math.round(height * ratio);
    context.setTransform(ratio, 0, 0, ratio, 0, 0);
  }

  function point(x, y, z, angle) {
    const cosine = Math.cos(angle), sine = Math.sin(angle);
    const rotatedX = x * cosine - z * sine;
    const rotatedZ = x * sine + z * cosine;
    const scale = 185 / (250 + rotatedZ);
    return {x: width / 2 + rotatedX * scale, y: height / 2 + y * scale, z: rotatedZ, scale};
  }

  function draw(time = 0) {
    context.clearRect(0, 0, width, height);
    const angle = reduceMotion || lowPower ? -.48 : time * .00028;
    const glow = context.createRadialGradient(width / 2, height / 2, 10, width / 2, height / 2, width * .5);
    glow.addColorStop(0, 'rgba(7,179,180,.13)');
    glow.addColorStop(1, 'rgba(0,1,3,0)');
    context.fillStyle = glow;
    context.fillRect(0, 0, width, height);

    context.strokeStyle = 'rgba(7,179,180,.08)';
    context.lineWidth = 1;
    for (let x = -width; x < width * 2; x += 24) {
      context.beginPath(); context.moveTo(x, height * .7); context.lineTo(width / 2 + (x - width / 2) * 1.8, height); context.stroke();
    }
    for (let y = height * .7; y < height; y += 16) {
      context.beginPath(); context.moveTo(0, y); context.lineTo(width, y); context.stroke();
    }

    const vertices = [[-72,-72,-72],[72,-72,-72],[72,72,-72],[-72,72,-72],[-72,-72,72],[72,-72,72],[72,72,72],[-72,72,72]];
    const edges = [[0,1],[1,2],[2,3],[3,0],[4,5],[5,6],[6,7],[7,4],[0,4],[1,5],[2,6],[3,7]];
    const projected = vertices.map(vertex => point(vertex[0], vertex[1], vertex[2], angle));
    context.lineWidth = 1.2;
    edges.forEach(edge => {
      const a = projected[edge[0]], b = projected[edge[1]];
      context.strokeStyle = `rgba(7,179,180,${.16 + ((a.z + b.z + 144) / 288) * .42})`;
      context.beginPath(); context.moveTo(a.x, a.y); context.lineTo(b.x, b.y); context.stroke();
    });

    const center = point(0, 0, 0, angle);
    context.save();
    context.translate(center.x, center.y);
    context.shadowColor = '#07b3b4'; context.shadowBlur = 20;
    context.strokeStyle = '#07b3b4'; context.lineWidth = 4;
    context.beginPath(); context.arc(0, 0, 42, 0, Math.PI * 1.68); context.stroke();
    context.shadowBlur = 8; context.lineCap = 'round'; context.lineWidth = 3;
    context.beginPath(); context.moveTo(0, -23); context.lineTo(0, 0); context.lineTo(17, 10); context.stroke();
    context.fillStyle = '#f3f4f4'; context.shadowBlur = 0; context.font = '700 10px ui-monospace, monospace'; context.textAlign = 'center'; context.fillText('GESTHORA', 0, 69);
    context.restore();

    for (let i = 0; i < 18; i++) {
      const px = (i * 71 + (reduceMotion ? 0 : time * .008)) % width;
      const py = 24 + ((i * 43) % Math.max(40, height - 48));
      context.fillStyle = i % 4 === 0 ? 'rgba(7,179,180,.7)' : 'rgba(7,179,180,.25)';
      context.fillRect(px, py, i % 4 === 0 ? 2 : 1, 1);
    }
    if (!reduceMotion && !lowPower) frame = requestAnimationFrame(draw);
  }

  resize();
  addEventListener('resize', resize);
  draw();
  addEventListener('pagehide', () => cancelAnimationFrame(frame), {once: true});
}

startClockScene(scene);
