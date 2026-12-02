// Sinaliza apenas reunião em andamento ou mídia reproduzindo. Nenhum conteúdo
// de áudio, vídeo ou página é transferido por este script.
(() => {
  let sessionId = '';
  let previousKind = '';
  const meetingHost = location.hostname === 'meet.google.com';

  function meetingInProgress() {
    if (!meetingHost || !/^\/[a-z]{3}-[a-z]{4}-[a-z]{3}(?:\/|$)/i.test(location.pathname)) return false;
    return [...document.querySelectorAll('button')].some(button =>
      /leave call|sair da chamada|end call|encerrar chamada/i.test(
        `${button.getAttribute('aria-label') || ''} ${button.getAttribute('title') || ''}`));
  }

  function mediaPlaying() {
    return [...document.querySelectorAll('video,audio')].some(media => {
      const box = media.getBoundingClientRect();
      const visible = box.width >= 100 && box.height >= 40 &&
        box.bottom > 0 && box.right > 0 &&
        box.top < window.innerHeight && box.left < window.innerWidth;
      return visible && !media.paused && !media.ended && media.readyState >= 2 &&
        (media.srcObject?.active || media.currentTime > 0 || media.duration === Infinity);
    });
  }

  function report() {
    // A aba oculta/minimizada não é uma atividade visível em outro monitor.
    const kind = document.visibilityState !== 'visible' ? '' :
      meetingInProgress() ? 'meeting' : !meetingHost && mediaPlaying() ? 'video' : '';
    if (kind && !sessionId) sessionId = crypto.randomUUID();
    if (!kind) sessionId = '';
    if (kind || previousKind !== kind) {
      chrome.runtime.sendMessage({type:'passive-media', kind, sessionId}).catch(() => {});
    }
    previousKind = kind;
  }

  for (const event of ['playing','pause','ended','emptied']) {
    document.addEventListener(event, report, true);
  }
  document.addEventListener('visibilitychange', report);
  window.addEventListener('pagehide', () => {
    chrome.runtime.sendMessage({type:'passive-media', kind:'', sessionId:''}).catch(() => {});
  });
  setInterval(report, 10000);
  report();
})();
