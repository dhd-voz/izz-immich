// Tasks and copy buttons. No storage, no network; without it every task is shown.
(function () {
  var said = document.getElementById('said');
  function pick(vi, en) { return document.documentElement.lang === 'en' ? en : vi; }
  // One task at a time. The address names it, so a link can lead straight to one.
  var OLD = { 'cai-dat': 'cai-moi', 'tai-ve': 'cai-moi', 'doi-chieu': 'cai-moi', 'bat-trang': 'cai-moi', 'sao-luu': 'cai-moi', 'co-gi-moi': 'cap-nhat', 'trang-dieu-khien': 'mo-trang' };
  var tasks = document.querySelectorAll('.task'), links = document.querySelectorAll('.tabs a');
  function show(jump) {
    var id = location.hash.slice(1); id = OLD[id] || id;
    var task = document.getElementById(id), known = !!task && task.classList.contains('task');
    if (!known) { if (id) return; id = tasks[0].id; }
    tasks.forEach(function (t) { t.classList.toggle('on', t.id === id); });
    links.forEach(function (a) {
      var on = a.hash === '#' + id; a.classList.toggle('on', on);
      if (on) a.setAttribute('aria-current', 'true'); else a.removeAttribute('aria-current');
    });
    if (known && jump) document.querySelector('.tabs').scrollIntoView();
  }
  addEventListener('hashchange', function () { show(true); });
  show(true);
  // A press on a card changes the task without moving the page.
  links.forEach(function (a) {
    a.addEventListener('click', function (e) { e.preventDefault(); history.pushState(null, '', a.hash); show(false); });
  });
  addEventListener('popstate', function () { show(false); });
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
