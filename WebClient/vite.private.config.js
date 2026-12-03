import { defineConfig } from 'vite';
import { resolve } from 'node:path';

export default defineConfig({
    base: './',
    plugins: [{
        name: 'bundle-private-web-dependencies',
        transformIndexHtml: {
            order: 'pre',
            handler(html) {
                // Bundle the local, versioned noble dependencies instead of loading the CDN.
                return html.replace(/<script type="importmap">[\s\S]*?<\/script>/, '');
            },
        },
    }],
    build: {
        outDir: 'dist-private',
        emptyOutDir: true,
        rollupOptions: {
            input: {
                directory: resolve(__dirname, 'private.html'),
                session: resolve(__dirname, 'remote.html'),
            },
        },
    },
});
