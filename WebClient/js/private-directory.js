import { isDeviceId, privateWebRequest } from './private-web-api.js';

const grid = document.getElementById('devices');
const status = document.getElementById('status');
const refreshButton = document.getElementById('refresh');
const directoryActions = document.getElementById('directory-actions');
const loginForm = document.getElementById('login');
const password = document.getElementById('password');
const returnDevice = new URLSearchParams(location.search).get('device');
const monitor = new DOMParser().parseFromString(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.4" aria-hidden="true"><rect x="3" y="4" width="18" height="13" rx="2"/><path d="M8 21h8m-4-4v4"/></svg>',
    'image/svg+xml',
).documentElement;

let pending = false;
let rendered = '';

async function loadThumbnail(deviceId, preview) {
    try {
        const response = await privateWebRequest(`devices/${deviceId}/thumbnail`, {
            signal: AbortSignal.timeout(5000),
        });
        if (!response.ok || !preview.isConnected) return;
        const blob = await response.blob();
        if (!preview.isConnected) return;
        const thumbnail = document.createElement('img');
        thumbnail.alt = '';
        const url = URL.createObjectURL(blob);
        thumbnail.onload = () => URL.revokeObjectURL(url);
        thumbnail.onerror = () => {
            URL.revokeObjectURL(url);
            thumbnail.remove();
        };
        thumbnail.src = url;
        preview.append(thumbnail);
    } catch {
        // An expired thumbnail or a stalled request only affects the preview.
    }
}

function renderDevice(device) {
    const item = document.createElement('li');
    const card = document.createElement(device.online ? 'a' : 'article');
    card.className = 'device';
    card.dataset.online = String(device.online === true);
    if (device.online) {
        card.href = `./remote.html?device=${device.device_id}`;
        card.target = '_blank';
        card.rel = 'noopener';
    }

    const preview = document.createElement('div');
    preview.className = 'preview';
    preview.append(monitor.cloneNode(true));
    if (device.online && device.thumbnail_updated_at) {
        void loadThumbnail(device.device_id, preview);
    }

    const details = document.createElement('div');
    details.className = 'device-details';
    const name = document.createElement('strong');
    name.className = 'device-name';
    name.textContent = device.display_name || device.device_id;
    const meta = document.createElement('span');
    meta.className = 'device-meta';
    meta.textContent = `编号 ${device.device_id} · ${device.online ? '在线' : '离线'}`;
    details.append(name, meta);
    card.append(preview, details);
    item.append(card);
    return item;
}

async function refresh() {
    if (pending) return;
    pending = true;
    refreshButton.disabled = true;
    try {
        const response = await privateWebRequest('devices', { signal: AbortSignal.timeout(5000) });
        if (response.status === 401) {
            directoryActions.hidden = true;
            loginForm.hidden = false;
            grid.replaceChildren();
            rendered = '';
            status.textContent = '';
            return;
        }
        if (!response.ok) throw new Error('无法读取设备列表，请重试。');
        const payload = await response.json();
        directoryActions.hidden = false;
        loginForm.hidden = true;
        if (isDeviceId(returnDevice)) {
            location.replace(`./remote.html?device=${returnDevice}`);
            return;
        }
        const devices = Array.isArray(payload.devices) ? payload.devices.filter(device => isDeviceId(device?.device_id)) : [];
        devices.sort((left, right) => Number(Boolean(right.online)) - Number(Boolean(left.online))
            || left.device_id.localeCompare(right.device_id));
        const snapshot = JSON.stringify(devices);
        if (rendered !== snapshot) {
            grid.replaceChildren(...devices.map(renderDevice));
            rendered = snapshot;
        }
        status.textContent = devices.length ? '' : '暂无设备';
    } catch (error) {
        status.textContent = error instanceof Error && error.message.endsWith('。')
            ? error.message
            : '无法读取设备列表，请重试。';
    } finally {
        status.hidden = !status.textContent;
        refreshButton.disabled = false;
        pending = false;
    }
}

function setStatus(message) {
    status.textContent = message;
    status.hidden = !message;
}

loginForm.addEventListener('submit', async event => {
    event.preventDefault();
    const button = loginForm.querySelector('button');
    button.disabled = true;
    try {
        const response = await privateWebRequest('session', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ password: password.value }),
            signal: AbortSignal.timeout(5000),
        });
        if (response.status === 401) {
            setStatus('服务器密码不正确。');
        } else if (response.status === 429) {
            setStatus('尝试次数过多，请稍后再试。');
        } else if (response.ok) {
            password.value = '';
            await refresh();
        } else {
            setStatus('暂时无法连接服务器，请重试。');
        }
    } catch {
        setStatus('暂时无法连接服务器，请重试。');
    } finally {
        button.disabled = false;
    }
});

document.getElementById('logout').addEventListener('click', async () => {
    try {
        const response = await privateWebRequest('session', { method: 'DELETE', signal: AbortSignal.timeout(5000) });
        if (response.ok) {
            await refresh();
            return;
        }
    } catch {
        // Report failure without changing the visible authentication state.
    }
    setStatus('退出失败，请重试。');
});

refreshButton.addEventListener('click', refresh);
document.addEventListener('visibilitychange', () => {
    if (!document.hidden && loginForm.hidden) void refresh();
});
window.setInterval(() => {
    if (!document.hidden && loginForm.hidden) void refresh();
}, 15000);
void refresh();
