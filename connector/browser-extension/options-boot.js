// Antes da primeira pintura, senão quem escolheu preto vê um flash de azul.
    // A chave e a lista espelham src/colorTheme.ts; mudar lá exige mudar aqui.
    (function () {
      var themes = ['blue', 'white', 'black'];
      var colors = {blue: '#020406', white: '#f3e9db', black: '#000000'};
      var theme = 'blue';
      try {
        var saved = localStorage.getItem('hour-counter-color-theme-v1');
        if (themes.indexOf(saved) !== -1) theme = saved;
      } catch (e) { /* storage bloqueado: segue no padrão */ }
      document.documentElement.setAttribute('data-hc-theme', theme);
      var meta = document.querySelector('meta[name="theme-color"]');
      if (meta) meta.content = colors[theme];
    })();
if(!location.hash)location.hash="#/minha-conta";
