// Copy buttons. No storage, no network; the page is complete without it.
(function () {
  var said = document.getElementById('said');
  function pick(vi, en) { return document.documentElement.lang === 'en' ? en : vi; }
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
})();
