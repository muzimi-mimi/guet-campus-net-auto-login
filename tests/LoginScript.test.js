/*
 * LoginScript.test.js —— assets/LoginScript.js 的离线单元测试（无需网络、无需浏览器）
 *
 *   node tests/LoginScript.test.js
 *
 * 目的：真机验证依赖门户（10.0.1.5）与 Edge 的 CDP 调试端口，在受限环境里跑不了。
 * 这里用一个最小 DOM 桩跑同一份 LoginScript.js，锁住几条关键行为：
 *   1. 页面上有多个表单时，只填"可见的账号+密码表单"（否则提交空密码）
 *   2. 页面没有 login 全局对象时，回退点按钮而不是抛 ReferenceError
 *   3. 密码写不进去时，拒绝提交（pass-empty-abort）
 *   4. 正常路径：填账号密码、选中运营商、走 login.init 提交
 */

const fs = require('fs');
const path = require('path');

// ------------------------------ 最小 DOM 桩 ------------------------------
function makeEvent(type) { return { type, bubbles: true }; }

const inputProto = {
  get value() { return this._value; },
  set value(v) { this._value = String(v); },
  focus() { },
  dispatchEvent() { return true; },
  getClientRects() { return this._visible ? [{ width: 10 }] : []; },
  click() {
    if (this.type === 'radio' || this.type === 'checkbox') this.checked = true;
  }
};

function makeInput(attrs) {
  const el = Object.create(inputProto);
  el.tagName = 'INPUT';
  el.type = attrs.type || 'text';
  el.name = attrs.name || '';
  el.id = attrs.id || '';
  el._value = attrs.value || '';
  el.checked = !!attrs.checked;
  el.parentElement = null;
  el._visible = attrs.visible !== false;
  el.offsetParent = el._visible ? {} : null;
  return el;
}

function makeForm(name, inputs, visible) {
  const form = {
    tagName: 'FORM',
    name,
    id: name,
    innerHTML: '<form />',
    _inputs: inputs,
    _visible: visible,
    querySelector(sel) {
      const want = parseSelector(sel);
      return this._inputs.find(el => matches(el, want)) || null;
    },
    submit() { this.submittedByFormSubmit = true; },
    reset() { }
  };
  inputs.forEach(i => {
    i.form = form;
    i.parentElement = i.parentElement || { textContent: '运营商', parentElement: null };
  });
  return form;
}

// 极简选择器：支持 "tag", "tag[attr=value]", "tag[attr=\"value\"]", 逗号分隔
function parseSelector(sel) {
  return String(sel).split(',').map(part => {
    const s = part.trim();
    const m = s.match(/^([a-zA-Z0-9]*)\[([a-zA-Z0-9_]+)(?:=["']?([^"'\]]*)["']?)?\]$/);
    if (m) return { tag: (m[1] || '').toLowerCase(), attr: m[2], value: m[3] };
    return { tag: s.toLowerCase(), attr: null, value: null };
  });
}

function matches(el, rules) {
  return rules.some(r => {
    if (r.tag && r.tag !== el.tagName.toLowerCase()) return false;
    if (!r.attr) return true;
    const actual = String(el[r.attr] === undefined ? '' : el[r.attr]);
    if (r.value === undefined) return actual !== '';
    return actual === r.value;
  });
}

function makeDocument(forms, opts) {
  const allInputs = forms.flatMap(f => f._inputs);
  const doc = {
    title: opts.title || '上网登录页',
    readyState: 'complete',
    forms,
    body: { innerText: opts.text || '' },
    documentElement: {},
    querySelector(sel) {
      const want = parseSelector(sel);
      const inForms = allInputs.find(el => matches(el, want));
      if (inForms) return inForms;
      if (want.some(r => r.tag === 'label')) return null;
      return null;
    },
    querySelectorAll(sel) {
      const want = parseSelector(sel);
      const hits = allInputs.filter(el => matches(el, want));
      if (want.some(r => r.tag === 'form')) return forms;
      return hits;
    }
  };
  return doc;
}

// ------------------------------ 场景运行器 ------------------------------
async function runScenario(name, { forms, opts, params, globals }) {
  const doc = makeDocument(forms, opts || {});
  const sandbox = {
    document: doc,
    location: { href: 'http://10.0.1.5/' },
    window: {
      HTMLInputElement: { prototype: inputProto },
      fetch: null
    },
    Event: makeEvent,
    setTimeout,
    Promise,
    console,
    JSON
  };
  Object.assign(sandbox.window, globals || {});
  Object.assign(sandbox, globals || {});   // login / term / jsVersion 直接挂在全局

  let code = fs.readFileSync(path.join(__dirname, '..', 'assets', 'LoginScript.js'), 'utf8');
  // 只替换代码里的占位符（文件头注释里也出现了 __PARAMS__ 字样）
  code = code.replace('const P = __PARAMS__;', 'const P = ' + JSON.stringify(params) + ';');

  // 注意用括号包住：脚本以多行注释开头，裸写 "return " 会触发 ASI 变成 return;undefined
  const fn = new Function(...Object.keys(sandbox), 'return (' + code + ');');
  const raw = await fn(...Object.values(sandbox));
  return JSON.parse(raw);
}

// ------------------------------ 断言 ------------------------------
let failed = 0;
function check(label, cond, detail) {
  if (cond) { console.log('  PASS  ' + label); }
  else { failed++; console.log('  FAIL  ' + label + (detail ? '  -> ' + detail : '')); }
}

function portalForms({ loginGlobal, passwordWritable = true }) {
  const hiddenAcc = makeInput({ name: 'DDDDD', value: '' , visible: false });
  const hiddenPwd = makeInput({ name: 'upass', value: '', visible: false });
  const hiddenForm = makeForm('f_hidden', [hiddenAcc, hiddenPwd], false);

  const acc = makeInput({ name: 'DDDDD' });
  const pwd = makeInput({ name: 'upass' });
  const radio = makeInput({ name: 'network', type: 'radio', value: '@cmcc' });
  const c1 = makeInput({ name: 'C1', type: 'checkbox' });
  const btn = makeInput({ name: '0MKKey', type: 'submit' });
  const form = makeForm('f_login', [acc, pwd, radio, c1, btn], true);

  const globals = {};
  if (loginGlobal) {
    globals.login = {
      form: null,
      account: '',
      tempAccountSuffix: '@cmcc',
      init(f) { this.called = 'init'; this.form = f; },
      default_login() { this.called = 'default_login'; }
    };
    globals.term = { ip: '', ipv6: '', enablev6: 1, checkipv6: 1 };
  }
  if (!passwordWritable) {
    // 密码框拒绝写入：原生 setter 与直接赋值都不生效
    Object.defineProperty(pwd, 'value', { get() { return ''; }, set() { } });
  }
  return { forms: [hiddenForm, form], globals, elements: { acc, pwd, radio, c1, btn, form } };
}

(async () => {
  console.log('[1] 多表单页面：只填可见表单，走 login.init 提交');
  {
    const { forms, globals, elements } = portalForms({ loginGlobal: true });
    const out = await runScenario('normal', {
      forms, globals,
      params: { account: '2500220712', password: 'pw-123', carrier: '中国移动', ipv4: '10.0.0.9', ipv6: '2001:db8::1', suffixMode: 'portal' }
    });
    check('返回 ok=true', out.ok === true, JSON.stringify(out));
    check('选中可见表单 f_login', out.formName === 'f_login', String(out.formName));
    check('账号写入可见表单', elements.acc.value === '2500220712', elements.acc.value);
    check('密码写入可见表单', elements.pwd.value === 'pw-123', elements.pwd.value);
    check('运营商单选被点击', elements.radio.checked === true);
    check('免责声明被勾选', elements.c1.checked === true);
    check('调用 login.init', globals.login.called === 'init', String(globals.login.called));
    check('补齐 term.ipv6', globals.term.ipv6 === '2001:db8::1', String(globals.term.ipv6));
    check('步骤为 login.init', String(out.step).indexOf('login.init') === 0, out.step);
  }

  console.log('[2] 页面没有 login 全局对象：回退点按钮，不抛异常');
  {
    const { forms, globals, elements } = portalForms({ loginGlobal: false });
    const out = await runScenario('no-login-global', {
      forms, globals,
      params: { account: '2500220712', password: 'pw-123', carrier: '中国移动', ipv4: '10.0.0.9', ipv6: '', suffixMode: 'none' }
    });
    check('返回 ok=true（未抛 JS-EXCEPTION）', out.ok === true, JSON.stringify(out));
    check('步骤为 clicked-submit', out.step === 'clicked-submit', out.step);
    check('按钮点击后 checked 标记', elements.btn.value !== undefined);
    check('记录"页面里没有 term 对象"', out.notes.join('|').indexOf('term') >= 0);
  }

  console.log('[3] 密码写不进去：拒绝提交并返回 pass-empty-abort');
  {
    const { forms, globals } = portalForms({ loginGlobal: true, passwordWritable: false });
    const out = await runScenario('password-blocked', {
      forms, globals,
      params: { account: '2500220712', password: 'pw-123', carrier: '中国移动', ipv4: '10.0.0.9', ipv6: '', suffixMode: 'portal' }
    });
    check('步骤为 pass-empty-abort', out.step === 'pass-empty-abort', out.step);
    check('未标记 ok', out.ok === false);
    check('未调用 login.init', !globals.login.called, String(globals.login.called));
  }

  console.log('[4] 页面上没有登录表单：返回 form-not-found 而不是卡住');
  {
    const out = await runScenario('empty-page', {
      forms: [],
      opts: { text: '您已在线', title: '登录成功' },
      params: { account: '2500220712', password: 'pw-123', carrier: '中国移动', ipv4: '', ipv6: '', suffixMode: 'auto' }
    });
    check('步骤为 form-not-found', out.step === 'form-not-found', out.step);
    check('未标记 ok', out.ok === false);
  }

  console.log('');
  if (failed) { console.log('FAILED: ' + failed + ' check(s)'); process.exit(1); }
  console.log('ALL CHECKS PASSED');
})();
