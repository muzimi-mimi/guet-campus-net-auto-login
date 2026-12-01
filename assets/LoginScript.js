/*
 * LoginScript.js —— 注入门户页面执行的自动填表脚本
 *
 * 由 lib/PortalBrowser.ps1 读取本文件，把 __PARAMS__ 替换成 JSON 后，
 * 通过 CDP Runtime.evaluate 在当前页面执行。入参：
 *   { account, password, carrier, ipv4, ipv6, suffixMode }
 *
 * 设计约束（都是踩过的坑）：
 *   1. 门户页是 JS 动态渲染的，离线页 HTML 里没有 form/input，必须等。
 *   2. 页面上有 f1~f5 多个表单，全局取第一个 upass 会填到看不见的表单里，
 *      提交出去是空密码 —— 必须先在"可见的账号+密码表单"里定位。
 *   3. 提交后页面会跳转，WebSocket 会被断开，所以脚本**提交完立刻返回**，
 *      不要在页面里 await 长延时；结果统一由 PowerShell 侧轮询 chkstatus 判定。
 *   4. 页面可能没有 login 全局对象，直接 login.form = ... 会抛 ReferenceError，
 *      导致整段脚本异常退出、一次都不提交 —— 必须 typeof 保护。
 */
(async () => {
  const P = __PARAMS__;
  const ACCOUNT = P.account;
  const PASSWORD = P.password;
  const CARRIER = P.carrier;
  const IPV4 = P.ipv4;
  const IPV6 = P.ipv6;
  const SUFFIX_MODE = P.suffixMode;

  const started = Date.now();
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const out = { ok: false, step: 'start', url: location.href, title: document.title, notes: [] };

  // 原生 setter + 事件，保证前端框架和门户自己的校验都能收到值
  const setVal = (el, v) => {
    try { Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set.call(el, v); }
    catch (e) { el.value = v; }
    ['input', 'change', 'keyup', 'blur'].forEach(t => el.dispatchEvent(new Event(t, { bubbles: true })));
  };

  const isVisible = el => !!(el && el.type !== 'hidden' && (el.offsetParent !== null || el.getClientRects().length > 0));

  // 1) 等表单出现（最多 30s）
  for (let i = 0; i < 60; i++) {
    if (document.querySelector('input[name="upass"]')) {
      out.notes.push('表单出现 耗时' + (i * 500) + 'ms');
      break;
    }
    await sleep(500);
  }

  // 2) 选出"真正要提交的那个表单"
  const pickForm = () => {
    const all = Array.from(document.querySelectorAll('form'));
    for (const f of all) {
      const a = f.querySelector('input[name="DDDDD"]'), p = f.querySelector('input[name="upass"]');
      if (a && p && isVisible(a) && isVisible(p)) return f;
    }
    for (const f of all) {
      const a = f.querySelector('input[name="DDDDD"]'), p = f.querySelector('input[name="upass"]');
      if (a && p) return f;
    }
    return window.f1 || document.forms[0] || null;
  };

  const form = pickForm();
  if (!form) { out.step = 'form-not-found'; return JSON.stringify(out); }
  out.formName = form.name || form.id || '(无名)';
  out.formCount = document.querySelectorAll('form').length;
  out.step = 'form-found';

  const acc = form.querySelector('input[name="DDDDD"]');
  const pwd = form.querySelector('input[name="upass"]');
  if (!acc || !pwd) {
    out.step = 'input-not-found';
    out.formHtml = (form.innerHTML || '').replace(/\s+/g, ' ').slice(0, 300);
    return JSON.stringify(out);
  }

  // 3) 填账号 / 密码
  acc.focus(); setVal(acc, ACCOUNT);
  pwd.focus(); setVal(pwd, PASSWORD);
  if (pwd.value.length === 0) {
    pwd.value = PASSWORD;
    pwd.dispatchEvent(new Event('input', { bubbles: true }));
    pwd.dispatchEvent(new Event('change', { bubbles: true }));
    out.notes.push('密码用直接赋值补了一次，长度=' + pwd.value.length);
  }
  out.notes.push('表单=' + out.formName + ' 账号=' + acc.value + ' 密码长度=' + pwd.value.length);

  // 4) 选运营商（门户 enable_r3=0：选择结果表现为账号后缀）
  out.isp = 'none';
  const radios = Array.from(document.querySelectorAll('div[name="ISP_radio"] input[name="network"], input[name="network"]'));
  if (radios.length) {
    let target = null;
    for (const r of radios) {
      let txt = '';
      if (r.id) { const l = document.querySelector('label[for="' + r.id + '"]'); if (l) txt += l.textContent; }
      let p = r.parentElement, d = 0;
      while (p && d < 4) { txt += ' ' + (p.textContent || ''); p = p.parentElement; d++; }
      if (txt.indexOf(CARRIER) >= 0) { target = r; break; }
    }
    if (!target) { for (const r of radios) { if (['@cmcc', 'cmcc', '2'].indexOf(String(r.value)) >= 0) { target = r; break; } } }
    if (!target) target = radios[0];
    target.click(); target.checked = true;
    target.dispatchEvent(new Event('change', { bubbles: true }));
    out.isp = 'radio value=' + target.value;
  } else {
    const sel = document.querySelector('select[name="ISP_select"]');
    if (sel) {
      for (const o of sel.options) { if ((o.textContent || '').indexOf(CARRIER) >= 0) { sel.value = o.value; break; } }
      sel.dispatchEvent(new Event('change', { bubbles: true }));
      out.isp = 'select value=' + sel.value;
    }
  }

  // 5) 勾免责声明（不勾登录会被拦下）
  const c1 = document.querySelector('input[name="C1"]');
  if (c1 && !c1.checked) {
    c1.click(); c1.checked = true;
    c1.dispatchEvent(new Event('change', { bubbles: true }));
    out.notes.push('已勾选免责声明 C1');
  }

  // 6) 补齐门户依赖的本机 IP：term.ipv6 为空时 ee() 会静默 return false
  try {
    if (typeof term !== 'undefined' && term) {
      if (IPV4) term.ip = IPV4;
      if (IPV6) term.ipv6 = IPV6;
      out.term = { ip: term.ip, ipv6: term.ipv6 };
    } else {
      out.notes.push('页面里没有 term 对象');
    }
  } catch (e) { out.notes.push('设置 term 失败:' + e.message); }
  try {
    if (typeof jsVersion === 'undefined') {
      window.jsVersion = (typeof fileVersion !== 'undefined' ? fileVersion : '4.X');
    }
  } catch (e) { }

  await sleep(300);

  // 7) 提交前的最后一次校验：空密码绝对不提交（门户只会回 ldap auth error）
  if (typeof login !== 'undefined' && login) {
    try { login.form = form; } catch (e) { out.notes.push('设置 login.form 失败:' + e.message); }
  }
  const checkAcc = form.querySelector('input[name="DDDDD"]');
  const checkPwd = form.querySelector('input[name="upass"]');
  if (checkAcc) setVal(checkAcc, ACCOUNT);
  if (checkPwd) setVal(checkPwd, PASSWORD);
  out.submitCheck = {
    form: form.name || form.id || '(无名)',
    account: checkAcc ? checkAcc.value : null,
    passLen: checkPwd ? checkPwd.value.length : -1
  };
  if (!checkPwd || out.submitCheck.passLen === 0) {
    out.step = 'pass-empty-abort';
    return JSON.stringify(out);
  }

  // 8) 提交（三种路径，逐级回退）
  let submitted = false;
  if (SUFFIX_MODE === 'none' && typeof login !== 'undefined' && login && typeof login.default_login === 'function') {
    try {
      login.account = ACCOUNT;          // 纯账号，不带后缀
      login.tempAccountSuffix = '';     // 明确清空后缀，绕开 setISP() 的拼接
      login.default_login();
      out.step = 'default_login(账号=' + login.account + ')';
      submitted = true;
    } catch (e) { out.notes.push('无后缀提交失败，回退门户方式:' + e.message); }
  }

  if (!submitted) {
    try {
      if (typeof login !== 'undefined' && login && typeof login.init === 'function') {
        login.init(form);               // 门户自己按下拉框拼后缀 => 2500220712@cmcc
        out.step = 'login.init(门户拼后缀)';
      } else {
        const btn = document.querySelector('input[name="0MKKey"]') ||
                    document.querySelector('input[type=submit], button[type=submit]');
        if (btn) { btn.click(); out.step = 'clicked-submit'; }
        else { form.submit(); out.step = 'form.submit'; }
      }
      submitted = true;
    } catch (e) { out.step = 'submit-error:' + e.message; }
  }

  out.ok = submitted;
  out.elapsedMs = Date.now() - started;
  return JSON.stringify(out);
})()
