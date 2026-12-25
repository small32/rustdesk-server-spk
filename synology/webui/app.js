const $ = (id) => document.getElementById(id);
const statusEl = $('status');
const loginEl = $('login');

function showStatus(text, error = false) {
  statusEl.textContent = text;
  statusEl.className = error ? 'status error' : 'status';
}

async function api(path, options = {}) {
  const res = await fetch(path, {
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json', ...(options.headers || {}) },
    ...options,
  });
  return res.json();
}

function renderConfig(cfg) {
  $('domain').value = cfg.domain || '';
  $('hbbs_port').value = cfg.hbbs_port;
  $('hbbr_port').value = cfg.hbbr_port;
  $('hbbs_ws_port').value = cfg.hbbs_port + 2;
  $('hbbs_nat_port').value = cfg.hbbs_port - 1;
  $('hbbr_ws_port').value = cfg.hbbr_port + 2;
  $('use_key').checked = cfg.use_key;
  $('key').value = cfg.key || '';
  $('key').disabled = !cfg.use_key;
  $('public_key').textContent = cfg.public_key ? '当前公钥：' + cfg.public_key : '';
}

$('use_key').addEventListener('change', () => {
  $('key').disabled = !$('use_key').checked;
});
[$('hbbs_port'), $('hbbr_port')].forEach((el) => {
  el.addEventListener('input', () => {
    const a = Number($('hbbs_port').value);
    const b = Number($('hbbr_port').value);
    if (a >= 3 && a <= 65533) {
      $('hbbs_ws_port').value = a + 2;
      $('hbbs_nat_port').value = a - 1;
    }
    if (b >= 1 && b <= 65533) $('hbbr_ws_port').value = b + 2;
  });
});

$('login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const res = await api('/api/login', {
    method: 'POST',
    body: JSON.stringify({ password: $('password').value }),
  });
  if (res.ok) {
    $('login-error').textContent = '';
    $('password').value = '';
    loginEl.hidden = true;
    await load();
  } else {
    $('login-error').textContent = res.error || '密码错误';
    $('login-error').className = 'status error';
  }
});

$('logout').addEventListener('click', async () => {
  await api('/api/logout', { method: 'POST', body: '{}' });
  loginEl.hidden = false;
  showStatus('');
});

$('save').addEventListener('click', async () => {
  const payload = {
    domain: $('domain').value.trim(),
    hbbs_port: Number($('hbbs_port').value),
    hbbr_port: Number($('hbbr_port').value),
    use_key: $('use_key').checked,
    key: $('key').value.trim(),
  };
  $('save').disabled = true;
  try {
    const res = await api('/api/config', { method: 'POST', body: JSON.stringify(payload) });
    showStatus(res.ok ? '设置已保存并重新加载' : (res.error || '保存失败'), !res.ok);
    if (res.ok) await load();
  } catch (err) {
    showStatus('请求失败：' + err.message, true);
  } finally {
    $('save').disabled = false;
  }
});

async function load() {
  const res = await api('/api/config');
  if (!res.authenticated) {
    loginEl.hidden = false;
    return;
  }
  loginEl.hidden = true;
  renderConfig(res.config);
}

load().catch(() => showStatus('无法连接管理服务', true));
