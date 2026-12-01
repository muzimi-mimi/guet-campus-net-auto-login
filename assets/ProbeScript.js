/*
 * ProbeScript.js —— 只读探测门户页面结构（对应 AutoLogin.ps1 -TestBrowser）
 *
 * 不填表、不提交，只报告页面上有没有登录表单、有哪些运营商选项。
 * 排查"浏览器自动化到底卡在哪一步"时用它，比看日志猜快得多。
 */
(async () => {
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const info = { url: location.href, title: document.title, ready: document.readyState, notes: [] };

  for (let i = 0; i < 20; i++) {
    if (document.querySelector('input[name="DDDDD"]')) break;
    await sleep(500);
  }

  info.hasAccountInput = !!document.querySelector('input[name="DDDDD"]');
  info.hasPassInput    = !!document.querySelector('input[name="upass"]');
  info.hasLoginButton  = !!document.querySelector('input[name="0MKKey"]');
  info.formCount       = document.querySelectorAll('form').length;
  info.disclaimer      = !!document.querySelector('input[name="C1"]');
  info.ispSelect       = !!document.querySelector('select[name="ISP_select"]');
  info.ispRadios       = Array.from(document.querySelectorAll('input[name="network"]'))
                              .map(r => r.value + '|' + ((r.parentElement && r.parentElement.textContent) || '').trim().slice(0, 12));
  info.hasTermGlobal   = (typeof term !== 'undefined');
  info.hasLoginGlobal  = (typeof login !== 'undefined');
  info.pageText        = (document.body.innerText || '').replace(/\s+/g, ' ').slice(0, 200);

  return JSON.stringify(info);
})()
