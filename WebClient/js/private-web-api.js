// The integrated WebClient uses a same-origin HttpOnly session. Device
// credentials are issued to the actual remote tab just before it connects.
export function privateWebRequest(path, options = {}) {
    return fetch(`/remote/api/${path}`, {
        ...options,
        mode: 'same-origin',
        credentials: 'same-origin',
        redirect: 'error',
        cache: 'no-store',
        headers: { ...options.headers, 'X-QuickDesk-Remote': '1' },
    });
}

export function isDeviceId(value) {
    return /^[0-9]{9}$/.test(value ?? '');
}
