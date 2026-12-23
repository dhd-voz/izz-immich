// Language switch and copy buttons. Loaded before the body so that an English
// visitor never sees the Vietnamese page flash. No storage, no network.
(function () {
  var root = document.documentElement;
  var titles = { vi: document.title, en: 'izz-immich: set up and look after an Immich photo server at home' };
  function show(lang) { root.lang = lang; root.dataset.lang = lang; document.title = titles[lang]; }
  show(new URLSearchParams(location.search).get('lang') === 'en' ? 'en' : 'vi');

  document.addEventListener('DOMContentLoaded', function () {
    var said = document.getElementById('said');
    function pick(vi, en) { return root.dataset.lang === 'en' ? en : vi; }

    document.querySelectorAll('a.lang').forEach(function (a) {
      a.addEventListener('click', function (e) {
        if (e.ctrlKey || e.metaKey || e.shiftKey) return;
        e.preventDefault();
        show(a.dataset.to);
        history.replaceState(null, '', a.getAttribute('href') + location.hash);
        document.querySelector('a.lang[data-to="' + (a.dataset.to === 'en' ? 'vi' : 'en') + '"]').focus();
      });
    });

    document.querySelectorAll('button.copy').forEach(function (b) {
      var code = document.getElementById(b.dataset.copy);
      var label = b.innerHTML;
      b.hidden = false;
      b.addEventListener('click', function () {
        Promise.resolve().then(function () { return navigator.clipboard.writeText(code.textContent); }).then(function () {
          b.textContent = said.textContent = pick('Đã chép', 'Copied');
        }, function () {
          // Clipboard refused: select the text so that Ctrl + C works.
          getSelection().selectAllChildren(code);
          b.textContent = said.textContent = pick('Nhấn Ctrl + C', 'Press Ctrl + C');
        }).then(function () {
          setTimeout(function () { b.innerHTML = label; said.textContent = ''; }, 2500);
        });
      });
    });
  });
})();
