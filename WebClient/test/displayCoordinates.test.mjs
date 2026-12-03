import assert from 'node:assert/strict';
import { test } from 'node:test';
import { MouseHandler } from '../js/input/mouse-handler.js';
import { TouchHandler } from '../js/input/touch-handler.js';
import { DataChannelHandler } from '../js/protocol/datachannel-handler.js';
import { decodeControlMessage, decodeEventMessage } from '../js/protocol/protobuf-messages.js';

for (const [originX, originY] of [[0, 0], [1920, 100], [-1280, -1024]]) {
    test(`physical mouse uses virtual desktop coordinates at ${originX},${originY}`, () => {
        const events = [];
        const video = { videoWidth: 2560, videoHeight: 2048,
            getBoundingClientRect: () => ({ left: 0, top: 0, width: 1280, height: 1024 }) };
        const handler = new MouseHandler(video, { sendMouseEvent: e => events.push(e) });
        handler.setRemoteDisplay(1280, 1024, originX, originY);
        handler._onMouseMove({ clientX: 640, clientY: 512 });
        handler._onWheel({ clientX: 1280, clientY: 1024, deltaX: 0, deltaY: 120, deltaMode: 0, preventDefault() {} });
        assert.deepEqual(events[0], { x: originX + 640, y: originY + 512 });
        assert.equal(events[1].x, originX + 1279);
        assert.equal(events[1].y, originY + 1023);
        assert.equal(handler._mapCoordinates({ clientX: -1, clientY: 0 }), null);
    });
}

async function setupRemoteDisplayTest() {
    const video = {
        videoWidth: 1600,
        videoHeight: 900,
        getBoundingClientRect: () => ({ left: 0, top: 0, width: 800, height: 450 }),
        async play() {},
    };
    const resolution = {};
    globalThis.document = {
        activeElement: video,
        addEventListener() {},
        getElementById(id) {
            if (id === 'remoteVideo') return video;
            if (id === 'connResolution') return resolution;
            return null;
        },
    };
    globalThis.localStorage = { getItem() { return null; } };
    globalThis.MediaStream = class {
        tracks = [];
        addTrack(track) { this.tracks.push(track); }
    };

    const { RemoteDesktopApp } = await import('../js/remote-main.js');
    const controls = [];
    const wireControls = [];
    const events = [];
    const channel = new DataChannelHandler();
    channel._eventReady = true;
    channel.eventChannel = {
        send(buffer) {
            events.push(decodeEventMessage(new Uint8Array(buffer)).mouseEvent);
        },
    };
    channel.controlChannel = {
        readyState: 'connecting',
        send(buffer) {
            const bytes = new Uint8Array(buffer);
            wireControls.push([...bytes]);
            controls.push(decodeControlMessage(bytes).videoControl.allowAdaptiveResolution);
        },
    };
    const openControl = () => {
        channel.controlChannel.readyState = 'open';
        channel._controlReady = true;
        app._syncDisplayInput(true);
    };
    const addTrack = (streamId) => {
        const track = Object.assign(new EventTarget(), { kind: 'video', readyState: 'live' });
        app._onTrack({ track, streams: streamId ? [{ id: streamId }] : [] });
        return track;
    };

    const touch = new TouchHandler({}, video, channel);
    const mouse = new MouseHandler(video, channel);
    const app = Object.create(RemoteDesktopApp.prototype);
    app._resetVideoState();
    Object.assign(app, { _log() {}, _setupInputHandlers() {}, dcHandler: channel, touchHandler: touch, mouseHandler: mouse });
    return { app, mouse, touch, video, resolution, events, controls, wireControls, openControl, addTrack };
}

test('display selection and layout refresh map signed origins to the video currently playing', async () => {
    const { app, mouse, touch, video, events, controls, openControl, addTrack } = await setupRemoteDisplayTest();
    const primary = { mediaStreamId: 'primary', screenId: 1, width: 1600, height: 900 };
    const secondary = { mediaStreamId: 'secondary', screenId: 2, width: 1600, height: 900, positionX: -1600, positionY: -900 };
    const primaryTrack = addTrack('primary');
    openControl();
    video.onloadedmetadata();
    assert.deepEqual(controls, []);

    app._onVideoLayout({ videoTracks: [primary, secondary], primaryScreenId: 1 });
    touch.click();
    assert.equal(events.at(-1).x, 800);

    app._selectDisplay(1);
    assert.deepEqual(video.srcObject.tracks, [primaryTrack]);
    assert.equal(mouse.remoteOriginX, 0);
    assert.deepEqual(controls, [true]);

    const secondaryTrack = addTrack('secondary');
    assert.deepEqual(video.srcObject.tracks, [secondaryTrack]);
    assert.deepEqual(controls, [true, false]);
    assert.equal(mouse.remoteWidth, 0);
    video.onloadedmetadata();
    touch.click();
    assert.equal(events.at(-1).x, -800);
    assert.equal(events.at(-1).y, -450);
    assert.equal(mouse.remoteOriginX, -1600);
    assert.deepEqual(controls, [true, false, true]);

    app._onVideoLayout({ videoTracks: [primary, { ...secondary, positionX: 1600, positionY: 100 }], primaryScreenId: 1 });
    touch.click();
    assert.equal(events.at(-1).x, 2400);
    assert.equal(events.at(-1).y, 550);

    app._selectDisplay(0);
    video.onloadedmetadata();
    touch.click();
    assert.equal(events.at(-1).x, 800);
    assert.equal(events.at(-1).y, 450);
});

test('decoded size changes preserve logical input and layout loss revokes adaptive resolution', async () => {
    const { app, mouse, touch, video, resolution, events, controls, wireControls, openControl, addTrack } = await setupRemoteDisplayTest();
    const display = { width: 1600, height: 900, positionX: -1600, positionY: -900 };
    addTrack();
    app._onVideoLayout({ videoTracks: [display] });
    assert.deepEqual(controls, []);
    video.onloadedmetadata();
    assert.deepEqual(controls, []);
    openControl();
    assert.deepEqual(wireControls, [[0x1a, 3, 0xa0, 1, 1]]);

    const pointer = { button: 0, clientX: 400, clientY: 225, preventDefault() {} };
    mouse._onMouseButton(pointer, true);
    assert.deepEqual(events.at(-1), { x: -800, y: -450, button: 1, buttonDown: true });

    for (const [width, height] of [[800, 450], [400, 225], [1600, 900]]) {
        video.videoWidth = width;
        video.videoHeight = height;
        video.onresize();
        assert.equal(resolution.textContent, [width, height].join('x'));
        assert.equal(mouse.remoteWidth, 1600);
        assert.equal(touch.remoteWidth, 1600);
        mouse._onMouseMove(pointer);
        assert.deepEqual(events.at(-1), { x: -800, y: -450 });
        assert.equal(touch.remoteOriginX, -1600);
        assert.equal(touch.remoteOriginY, -900);
    }

    app._onVideoLayout({ videoTracks: [{ ...display, width: 0 }] });
    assert.deepEqual(wireControls.at(-1), [0x1a, 3, 0xa0, 1, 0]);
    assert.deepEqual(events.at(-1), { button: 1, buttonDown: false });

    const eventCount = events.length;
    video.videoWidth = 400;
    video.videoHeight = 225;
    video.onresize();
    mouse._onMouseMove(pointer);
    touch.click();
    touch._sendScroll(5, 5);
    assert.equal(events.length, eventCount);
    assert.deepEqual(controls, [true, false]);

    app._onVideoLayout({ videoTracks: [display] });
    touch.click();
    assert.equal(events.at(-1).x, -800);
    assert.equal(events.at(-1).y, -450);
    assert.deepEqual(controls, [true, false, true]);
});

test('missing or ambiguous layouts keep scaling disabled', async () => {
    const { app, mouse, video, controls, openControl, addTrack } = await setupRemoteDisplayTest();
    addTrack('first');
    addTrack('second');
    video.onloadedmetadata();
    openControl();
    app._onVideoLayout({ videoTracks: [{ width: 1920, height: 1080 }] });
    assert.deepEqual(controls, []);
    assert.equal(mouse.remoteWidth, 1600);

    app._onVideoLayout({ videoTracks: [{ mediaStreamId: 'missing', width: 1920, height: 1080 }] });
    assert.deepEqual(controls, []);
    assert.equal(mouse.remoteWidth, 1600);
});
