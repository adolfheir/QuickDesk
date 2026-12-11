import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Layouts
import QtCore
import QuickDesk 1.0

import "../"
import "../component"
import "../pages"
import "../quickdeskcomponent"

ApplicationWindow {
    id: root
    width: 900
    height: 600
    minimumWidth: 900
    maximumWidth: 900
    minimumHeight: 600
    maximumHeight: 600
    visible: true
    title: qsTr("QuickDesk")
    color: Theme.background
    
    onClosing: function(close) {
        close.accepted = false
        root.hide()
        SystemTrayManager.minimizeToTray()
    }

    // Example {}
    
    // One control view per device, either in the tabbed workspace or detached.
    property var remoteWindow: null
    property var detachedWindows: ({})
    property var tabOrder: []
    property var screenWall: null
    // Only these sessions may be torn down by the wall. An API session
    // or a separately controlled device is never owned by a thumbnail.
    property var wallOnlySessions: ({})
    property var wallAttempts: ({})
    property var wallFailures: ({})
    property var wallDisplaySources: ({})
    property var wallExcludedSessions: []
    property bool workspaceInitialized: false
    readonly property string workspaceScope: {
        var server = mainController ? mainController.serverManager : null
        var account = mainController ? mainController.authManager : null
        return JSON.stringify([server ? server.serverUrl : "", account && account.isLoggedIn ? account.userId : 0])
    }

    readonly property var wallUnavailableSessions: {
        var manager = mainController ? mainController.clientManager : null
        var server = mainController ? mainController.serverManager : null
        return wallExcludedSessions.concat(manager && server
            ? manager.connectedDeviceIds.filter(function(id) {
                return manager.connectionServerUrl(id) !== server.serverUrl
            }) : [])
    }

    onWorkspaceScopeChanged: {
        if (!workspaceInitialized || !mainController || !mainController.clientManager) return
        // Old sessions can remain open, but IDs alone cannot identify them in the new workspace.
        wallExcludedSessions = mainController.clientManager.connectedDeviceIds.slice()
        if (screenWall) screenWall.close()
        wallFailures = ({})
        wallInputGroup.stop()
        wallFileBatch.rows = []
    }

    Settings {
        id: workspaceSettings
        category: "RemoteWorkspace"
        property string scopedDetachedGeometry: "{}"
        property string scopedDetachedPreference: "{}"
        property string wallLayouts: "{}"
    }

    Component {
        id: controlWindowComponent
        RemoteWindow {}
    }

    WallInputGroup {
        id: wallInputGroup
        manager: mainController ? mainController.clientManager : null
    }

    WallFileBatch {
        id: wallFileBatch
        clientManager: mainController ? mainController.clientManager : null
    }

    Component {
        id: wallWindowComponent
        ScreenWall {}
    }
    
    // Main controller - reuse existing controller
    property MainController mainController: MainController {
        id: mainControllerObj
        
        onInitializationFailed: function(error) {
            toast.show(qsTr("QuickDesk 初始化失败。"), QDToast.Type.Error)
            console.error("Initialization failed:", error)
        }
    }
    
    // Listen to API requests to show remote window (e.g. from WebSocket API with showWindow=true)
    Connections {
        target: mainController

        function onTrustConfirmationRequested(confirmationId, deviceId, toolName,
                                               argumentsJson, riskLevel, reasons, timeoutSecs) {
            var window = root.controlWindowFor(deviceId) || root.remoteWindow
            if (!window) {
                var windows = Object.values(root.detachedWindows)
                window = windows.find(function(candidate) { return candidate.active }) || windows[0]
            }
            if (window)
                window.presentTrustConfirmation(confirmationId, deviceId, toolName,
                                                argumentsJson, riskLevel, reasons, timeoutSecs)
        }

        function onRequestShowRemoteWindow(deviceId) {
            console.log("API requested showRemoteWindow:", deviceId)
            root.showRemoteWindow(deviceId)
        }
    }

    // §2.25 — surface native-messaging protocol mismatch to the user so
    // they know to upgrade. Fires once per helloResponse when the host's
    // protocol_version disagrees with Qt's (currently 3).
    Connections {
        target: mainController ? mainController.hostManager : null
        enabled: mainController != null && mainController.hostManager != null

        function onNativeMessagingProtocolMismatch(hostVersion, qtVersion) {
            console.warn("Native-messaging protocol mismatch: host=" + hostVersion
                         + " qt=" + qtVersion)
            toast.show(qsTr("Host version mismatch — please upgrade QuickDesk."),
                       QDToast.Type.Warning)
        }
    }

    // Listen to connection state changes to save device credentials
    Connections {
        target: mainController ? mainController.clientManager : null
        
        function onFileTransferTasksChanged() { root.releaseUnusedWallSessions() }

        function onConnectionAdded(deviceId) {
            if (!root.wallAttempts[deviceId]) return
            root.setWallEntry("wallAttempts", deviceId, "connecting")
            mainController.clientManager.setAudioEnabled(deviceId, false)
        }

        function onDisplayListChanged(deviceId, displays, activeDisplayIndex) {
            // A session exposes only its current source. The wall observes it
            // without issuing selectDisplay on a shared stream.
            root.setWallEntry("wallDisplaySources", deviceId,
                displays.length > 1 && activeDisplayIndex >= 0 && activeDisplayIndex < displays.length
                    ? {index: activeDisplayIndex, count: displays.length} : null)
        }

        function onConnectionRemoved(deviceId) {
            root.setWallEntry("wallDisplaySources", deviceId, "")
            root.wallExcludedSessions = root.wallExcludedSessions.filter(function(id) { return id !== deviceId })
            if (root.wallOnlySessions[deviceId]) {
                var remaining = Object.assign({}, root.wallOnlySessions)
                delete remaining[deviceId]
                root.wallOnlySessions = remaining
            }
        }

        function onConnectionStateChanged(deviceId, state, hostInfo) {
            console.log("MainWindow: Connection state changed:", deviceId, "->", state)
            
            if (state === "connected") root.setWallEntry("wallFailures", deviceId, "")
            if (root.wallAttempts[deviceId]) {
                if (state === "connected") {
                    root.setWallEntry("wallAttempts", deviceId, "")
                    root.retainWallSession(deviceId, {audioEnabled: true, previewOnly: true})
                } else if (state === "failed" || state === "disconnected") {
                    root.setWallEntry("wallAttempts", deviceId, "")
                    root.setWallEntry("wallFailures", deviceId, "failed")
                }
            }
            if (state === "failed" && root.wallOnlySessions[deviceId]
                    && root.screenWall && root.screenWall.containsDevice(deviceId)
                    && !root.wallUnavailableSessions.includes(deviceId))
                root.setWallEntry("wallFailures", deviceId, "failed")


        }

        function onErrorOccurred(deviceId, code, message) {
            if (root.wallAttempts[deviceId] || root.wallFailures[deviceId]) {
                root.setWallEntry("wallAttempts", deviceId, "")
                root.setWallEntry("wallFailures", deviceId,
                    code === "INVALID_CODE" ? "credentials" : "failed")
            }

        }
    }
    
    Connections {
        target: SystemTrayManager
        function onShowWindowRequested() {
            root.show()
            root.raise()
            root.requestActivate()
        }
    }
    
    Component.onCompleted: {
        console.log("MainWindow.qml loaded, initializing...")
        workspaceInitialized = true
        mainController.initialize()
    }
    
    Component.onDestruction: {
        console.log("MainWindow.qml unloading, shutting down...")
        if (mainController) mainController.shutdown()
        console.log("MainWindow.qml unload finish")
    }
    
    function wallLayouts() {
        try { return JSON.parse(workspaceSettings.wallLayouts) || {} }
        catch (error) { return {} }
    }

    function setWallEntry(propertyName, deviceId, value) {
        var entries = Object.assign({}, root[propertyName])
        if (value) entries[deviceId] = value
        else delete entries[deviceId]
        root[propertyName] = entries
    }

    // A manually supplied code is for this attempt only; it is never saved by the wall.
    function startWallConnection(deviceId, suppliedCode) {
        if (!screenWall || !screenWall.containsDevice(deviceId) || wallAttempts[deviceId]
                || wallUnavailableSessions.includes(deviceId) || controlWindowFor(deviceId)) return
        var rtc = mainController.clientManager.getConnectionRtcState(deviceId)
        if (rtc === RtcStatus.Connected || rtc === RtcStatus.Connecting) return
        var cloud = mainController.cloudDeviceManager
        var history = mainController.remoteDeviceManager
        var account = mainController.authManager
        var code = suppliedCode || (account && account.isLoggedIn && cloud ? cloud.getDeviceAccessCode(deviceId) : "")
        if (!code && history) code = history.getDevicePassword(deviceId)
        if (!code) {
            setWallEntry("wallFailures", deviceId, "credentials")
            return
        }
        setWallEntry("wallFailures", deviceId, "")
        setWallEntry("wallAttempts", deviceId, "verifying")
        if (!mainController.connectToRemoteHost(deviceId, code)) {
            setWallEntry("wallAttempts", deviceId, "")
            setWallEntry("wallFailures", deviceId, "failed")
        }
    }

    function cancelWallConnection(deviceId) {
        if (!wallAttempts[deviceId]) return
        // Clear the attempt before the synchronous disconnect signal arrives.
        setWallEntry("wallAttempts", deviceId, "")
        setWallEntry("wallFailures", deviceId, "")
        if (!controlWindowFor(deviceId)) mainController.disconnectFromRemoteHost(deviceId)
    }

    function releaseUnusedWallAttempts() {
        for (var id of Object.keys(wallAttempts)) {
            if (screenWall && screenWall.containsDevice(id)) continue
            cancelWallConnection(id)
        }
        for (var failedId of Object.keys(wallFailures)) {
            if (!screenWall || !screenWall.containsDevice(failedId))
                setWallEntry("wallFailures", failedId, "")
        }
    }

    function normalizedWallSlots(stored) {
        var slots = []
        var seen = new Set()
        if (Array.isArray(stored)) {
            for (var id of stored) {
                var valid = typeof id === "string" && !!id && !seen.has(id)
                slots.push(valid ? id : "")
                if (valid) seen.add(id)
            }
        }
        while (slots.length > 4 && !slots[slots.length - 1]) slots.pop()
        while (slots.length < 4) slots.push("")
        return slots
    }

    function wallWorkspace(scope) {
        var stored = wallLayouts()[scope]
        if (!stored || Array.isArray(stored) || !Array.isArray(stored.groups))
            return {active: 0, groups: [{name: "", slots: normalizedWallSlots(stored)}], gridSize: 4}
        var groups = [{name: "", slots: normalizedWallSlots(stored.groups[0] && stored.groups[0].slots)}]
        var names = new Set()
        for (var row of stored.groups.slice(1, 24)) {
            if (!row || typeof row.name !== "string") continue
            var name = row.name.trim().slice(0, 32)
            var key = name.toLowerCase()
            if (!name || names.has(key)) continue
            names.add(key)
            groups.push({name: name, slots: normalizedWallSlots(row.slots)})
        }
        var active = Number.isInteger(stored.active) && stored.active >= 0 && stored.active < groups.length
            ? stored.active : 0
        return {active: active, groups: groups, gridSize: [4, 6, 9].includes(stored.gridSize) ? stored.gridSize : 4}
    }

    function keepWallPreview(deviceId) {
        return screenWall && screenWall.visible && screenWall.containsDevice(deviceId)
            && !wallUnavailableSessions.includes(deviceId)
            && mainController.clientManager.getConnectionRtcState(deviceId) === RtcStatus.Connected
    }

    function retainWallSession(deviceId, state) {
        wallOnlySessions = Object.assign({}, wallOnlySessions, {[deviceId]: state})
        mainController.clientManager.setAudioEnabled(deviceId, false)
    }

    function hasOngoingWallTransfer(deviceId) {
        return mainController.clientManager.fileTransferTasks.some(function(task) {
            return task.deviceId === deviceId &&
                ["queued", "uploading", "downloading", "cancelling", "uncertain"].indexOf(task.status) >= 0
        })
    }

    function wallGroupCanStop(deviceId) {
        return !!deviceId && !wallUnavailableSessions.includes(deviceId)
            && !controlWindowFor(deviceId) && !hasOngoingWallTransfer(deviceId)
            && !!(wallAttempts[deviceId] || wallOnlySessions[deviceId])
    }

    function stopWallGroup(devices) {
        for (var id of devices) {
            if (!screenWall || !screenWall.containsDevice(id) || !wallGroupCanStop(id)) continue
            if (wallAttempts[id]) {
                cancelWallConnection(id)
            } else {
                setWallEntry("wallOnlySessions", id, "")
                setWallEntry("wallFailures", id, "")
                mainController.clientManager.disconnectFromHost(id)
            }
        }
    }

    function releaseUnusedWallSessions() {
        var sessions = Object.keys(wallOnlySessions)
        for (var i = 0; i < sessions.length; i++) {
            var id = sessions[i]
            var inWall = screenWall && screenWall.visible && screenWall.containsDevice(id)
                && !wallUnavailableSessions.includes(id)
            if (inWall || hasOngoingWallTransfer(id)) continue
            var remaining = Object.assign({}, wallOnlySessions)
            delete remaining[id]
            wallOnlySessions = remaining
            if (!controlWindowFor(id))
                mainController.clientManager.disconnectFromHost(id)
        }
    }

    function wallDeviceCatalog() {
        if (!mainController) return []
        var cloud = mainController.cloudDeviceManager
        var history = mainController.remoteDeviceManager || null
        var rows = cloud && mainController.authManager && mainController.authManager.isLoggedIn
            ? cloud.myDevices.map(function(row) { return {id: row.device_id, name: root.displayDeviceName(row.device_id), offline: row.online === false || row.logged_in === false} })
            : []
        return history ? rows.concat(history.deviceList.map(function(row) {
            return {id: row.deviceId, name: row.deviceName}
        })) : rows
    }

    function openScreenWall() {
        if (!screenWall) {
            var scope = workspaceScope
            var workspace = wallWorkspace(scope)
            var window = wallWindowComponent.createObject(null, {
                clientManager: mainController.clientManager,
                fileBatch: wallFileBatch,
                inputGroup: wallInputGroup,
                localDeviceId: mainController.deviceId,
                prepareGroupControl: root.prepareWallGroupControl,
                nameFor: root.displayDeviceName,
                deviceCatalog: Qt.binding(root.wallDeviceCatalog),
                openControl: root.showOrSwitchToDevice,
                slots: workspace.groups[workspace.active].slots,
                wallGroups: workspace.groups,
                activeGroup: workspace.active,
                gridSize: workspace.gridSize,
                excludedSessions: Qt.binding(function() { return root.wallUnavailableSessions }),
                attempts: Qt.binding(function() { return root.wallAttempts }),
                failures: Qt.binding(function() { return root.wallFailures }),
                displaySources: Qt.binding(function() { return root.wallDisplaySources }),
                connectDevice: root.startWallConnection,
                cancelConnection: root.cancelWallConnection,
                stopGroup: root.stopWallGroup
            })
            if (!window) {
                toast.show(qsTr("Could Not Open Screen Wall"), QDToast.Type.Error)
                return null
            }
            screenWall = window
            window.stoppableDevices = Qt.binding(function() {
                return window.slots.filter(function(id) { return root.wallGroupCanStop(id) })
            })
            function saveWallLayout() {
                var layouts = root.wallLayouts()
                layouts[scope] = window.exportWallWorkspace()
                workspaceSettings.wallLayouts = JSON.stringify(layouts)
            }
            window.gridEdited.connect(saveWallLayout)
            window.slotsEdited.connect(function(slots) {
                saveWallLayout()
                root.releaseUnusedWallAttempts()
                root.releaseUnusedWallSessions()
            })
            window.finished.connect(function() {
                if (screenWall === window) screenWall = null
                root.releaseUnusedWallAttempts()
                root.releaseUnusedWallSessions()
                window.destroy()
            })
        }
        if (screenWall.visibility === Window.Minimized) screenWall.showNormal()
        else screenWall.show()
        screenWall.raise()
        screenWall.requestActivate()
        return screenWall
    }

    function prepareWallGroupControl(sourceId, selection) {
        if (!root.showOrSwitchToDevice(sourceId)) return
        var window = root.controlWindowFor(sourceId)
        if (window) wallInputGroup.prepare(window, sourceId, selection)
    }

    function addDeviceToWall(deviceId) {
        var wall = openScreenWall()
        if (wall && wallUnavailableSessions.includes(deviceId)) {
            toast.show(qsTr("This session belongs to a different workspace."), QDToast.Type.Info)
            return
        }
        if (wall) wall.addDevice(deviceId, -1)
    }

    function controlWindowFor(deviceId) {
        if (detachedWindows[deviceId]) return detachedWindows[deviceId]
        if (remoteWindow && remoteWindow.connectionModel.indexOf(deviceId) >= 0)
            return remoteWindow
        return null
    }

    function focusControlWindow(window, deviceId) {
        window.currentTabIndex = window.connectionModel.indexOf(deviceId)
        if (window.visibility === Window.Minimized) window.showNormal()
        else window.show()
        window.raise()
        window.requestActivate()
        window.focusDesktop()
    }

    function showOrSwitchToDevice(deviceId) {
        return openRemoteWorkspace(deviceId, false, true)
    }

    function connectionExists(deviceId) {
        return mainController.clientManager.connectedDeviceIds.indexOf(deviceId) >= 0
    }

    function displayDeviceName(deviceId) {
        return mainController && mainController.cloudDeviceManager
            ? mainController.cloudDeviceManager.getDeviceDisplayName(deviceId) || deviceId : deviceId
    }

    function geometryMap() {
        try { return JSON.parse(workspaceSettings.scopedDetachedGeometry) || {} }
        catch (error) { return {} }
    }

    function detachedKey(deviceId) {
        return JSON.stringify([root.workspaceScope, deviceId])
    }

    function detachedPreferences() {
        try { return JSON.parse(workspaceSettings.scopedDetachedPreference) || {} }
        catch (error) { return {} }
    }

    function rememberDetachedPreference(deviceId, detached) {
        if (wallUnavailableSessions.includes(deviceId)) return
        var map = detachedPreferences()
        var key = detachedKey(deviceId)
        if (detached) map[key] = true
        else delete map[key]
        workspaceSettings.scopedDetachedPreference = JSON.stringify(map)
    }

    function saveDetachedGeometry(key, geometry) {
        if (!geometry) return
        var map = geometryMap()
        map[key] = geometry
        workspaceSettings.scopedDetachedGeometry = JSON.stringify(map)
    }

    function fitDetachedGeometry(window, geometry, screen) {
        if (!screen) return
        if (window.screen !== screen) window.screen = screen
        var available = ScreenGeometryProvider.availableGeometryForWindow(window)
        if (!available.valid) return
        var frame = ScreenGeometryProvider.frameMarginsForWindow(window)
        var left = frame.valid && frame.left > 0 ? frame.left : 12
        var top = frame.valid && frame.top > 0 ? frame.top : 40
        var right = frame.valid && frame.right > 0 ? frame.right : 12
        var bottom = frame.valid && frame.bottom > 0 ? frame.bottom : 12
        window.width = Math.min(available.width - left - right, geometry.width)
        window.height = Math.min(available.height - top - bottom, geometry.height)
        window.x = Math.max(available.x + left,
            Math.min(geometry.x, available.x + available.width - right - window.width))
        window.y = Math.max(available.y + top,
            Math.min(geometry.y, available.y + available.height - bottom - window.height))
        window.hasAutoResized = true
    }

    function detachedPlacement(geometry, screens, fallback) {
        var matches = geometry.screenName ? screens.filter(function(screen) {
            return screen.name === geometry.screenName
        }) : []
        if (matches.length === 1 && Number.isFinite(geometry.screenX) && Number.isFinite(geometry.screenY)) {
            var screen = matches[0]
            return {screen: screen, geometry: Object.assign({}, geometry, {
                x: screen.virtualX + geometry.x - geometry.screenX,
                y: screen.virtualY + geometry.y - geometry.screenY
            })}
        }
        var target = screens.find(function(screen) {
            return geometry.x >= screen.virtualX && geometry.y >= screen.virtualY
                && geometry.x < screen.virtualX + screen.width
                && geometry.y < screen.virtualY + screen.height
        }) || fallback
        return {screen: target, geometry: geometry}
    }

    function restoreDetachedGeometry(window, key) {
        var geometry = geometryMap()[key]
        if (!geometry) return
        var placement = detachedPlacement(geometry, Qt.application.screens, root.screen)
        fitDetachedGeometry(window, placement.geometry, placement.screen)
    }

    function rememberTab(deviceId) {
        tabOrder = tabOrder.filter(function(id) {
            return id !== deviceId && root.controlWindowFor(id)
        }).concat([deviceId])
    }

    function tabInsertionIndex(window, deviceId) {
        var rank = tabOrder.indexOf(deviceId)
        if (rank < 0) return window.connectionModel.count
        for (var i = 0; i < window.connectionModel.count; ++i) {
            if (tabOrder.indexOf(window.connectionModel.deviceIdAt(i)) > rank)
                return i
        }
        return window.connectionModel.count
    }

    function createControlWindow(detachedDeviceId) {
        var window = controlWindowComponent.createObject(null, {
            mainController: root.mainController,
            clientManager: mainController.clientManager,
            localDeviceId: mainController.deviceId,
            detachedDeviceId: detachedDeviceId,
            detachedDeviceName: detachedDeviceId ? displayDeviceName(detachedDeviceId) : "",
            keepPreview: root.keepWallPreview,
            retainPreview: root.retainWallSession,
            wallAvailable: true,
            inputGroup: wallInputGroup
        })
        if (!window) {
            toast.show(qsTr("Failed to create RemoteWindow"), QDToast.Type.Error)
            return null
        }
        var geometryKey = detachedKey(detachedDeviceId)
        var rememberGeometry = detachedDeviceId && !wallUnavailableSessions.includes(detachedDeviceId)
        if (rememberGeometry) {
            restoreDetachedGeometry(window, geometryKey)
            window.detachedGeometrySettled.connect(function(geometry) {
                root.saveDetachedGeometry(geometryKey, geometry)
            })
        }
        if (detachedDeviceId) window.screenChanged.connect(function() {
            if (!window.visible || window.visibility !== Window.Windowed) return
            Qt.callLater(function() {
                if (root.detachedWindows[detachedDeviceId] !== window
                        || window.visibility !== Window.Windowed) return
                root.fitDetachedGeometry(window, {
                    x: window.x, y: window.y, width: window.width, height: window.height
                }, window.screen || root.screen)
            })
        })
        window.finished.connect(function() {
            if (detachedDeviceId) {
                if (rememberGeometry) saveDetachedGeometry(geometryKey, window.lastWindowedGeometry)
                if (detachedWindows[detachedDeviceId] === window) {
                    var next = Object.assign({}, detachedWindows)
                    delete next[detachedDeviceId]
                    detachedWindows = next
                }
            } else if (remoteWindow === window) {
                remoteWindow = null
            }
            window.destroy()
        })
        window.detachRequested.connect(function(deviceId) { root.moveControlWindow(deviceId, true) })
        window.dockRequested.connect(function(deviceId) { root.moveControlWindow(deviceId, false) })
        window.addToWallRequested.connect(function(deviceId) { root.addDeviceToWall(deviceId) })
        return window
    }

    function moveControlWindow(deviceId, detach) {
        var source = controlWindowFor(deviceId)
        if (!source || (detach ? source !== remoteWindow : !source.detachedDeviceId)) return
        if (source.trustConfirmationOpen) return
        if (detach && mainController.clientManager.getConnectionRtcState(deviceId) !== RtcStatus.Connected)
            return
        var target = detach ? createControlWindow(deviceId) : (remoteWindow || createControlWindow(""))
        if (!target) return
        var index = source.connectionModel.indexOf(deviceId)
        var state = source.captureWindowState(deviceId)
        // Retire the old input owner before activating the new one. This never
        // touches the underlying ClientManager connection.
        source.removeConnection(index)
        if (detach) {
            detachedWindows = Object.assign({}, detachedWindows, {[deviceId]: target})
        } else {
            remoteWindow = target
        }
        target.insertConnection(deviceId, detach ? 0 : tabInsertionIndex(target, deviceId))
        target.restoreWindowState(deviceId, state)
        rememberDetachedPreference(deviceId, detach)
        focusControlWindow(target, deviceId)
    }

    function closeRemoteWindowTab(deviceId, needDisconnect) {
        var window = controlWindowFor(deviceId)
        if (window) window.closeConnection(window.connectionModel.indexOf(deviceId), needDisconnect)
    }

    function showRemoteWindow(deviceId, allowPendingConnection) {
        // API requests retain their original tab behavior.
        return openRemoteWorkspace(deviceId, allowPendingConnection, false)
    }

    function openRemoteWorkspace(deviceId, allowPendingConnection, userInitiated) {
        var window = controlWindowFor(deviceId)
        if (!window) {
            if (!allowPendingConnection && !connectionExists(deviceId)) return false
            var restoreDetached = userInitiated && !wallUnavailableSessions.includes(deviceId)
                && detachedPreferences()[detachedKey(deviceId)] === true
            if (restoreDetached) {
                window = createControlWindow(deviceId)
                if (window)
                    detachedWindows = Object.assign({}, detachedWindows, {[deviceId]: window})
            }
            if (!window) {
                if (!remoteWindow) remoteWindow = createControlWindow("")
                if (!remoteWindow) return false
                window = remoteWindow
            }
            rememberTab(deviceId)
            window.addConnection(deviceId)
            var previous = wallOnlySessions[deviceId]
            if (previous) {
                var remaining = Object.assign({}, wallOnlySessions)
                delete remaining[deviceId]
                wallOnlySessions = remaining
                if (previous.previewOnly !== true) window.restoreWindowState(deviceId, previous)
                mainController.clientManager.setAudioEnabled(deviceId, previous.audioEnabled)
            }
        }
        focusControlWindow(window, deviceId)
        return true
    }

    function disconnectFromRemoteHost(deviceId) {
        closeRemoteWindowTab(deviceId, false)
        if (mainController && mainController.clientManager)
            mainController.clientManager.disconnectFromHost(deviceId)
    }

    PrivateDevicesPage {
        anchors.fill: parent
        mainController: root.mainController
        onConnectionFailed: function(message) { toast.show(message, QDToast.Type.Error) }
        onCopied: function(message) { toast.show(message, QDToast.Type.Success) }
        onConfigurationSaved: function(restartRequired) {
            toast.show(restartRequired ? qsTr("服务器配置已保存，重启 QuickDesk 后本机将重新注册。")
                                       : qsTr("服务器配置已保存。"), QDToast.Type.Info)
        }
    }

    // Monitor client connection state changes
    Connections {
        target: root.mainController ? root.mainController.clientManager : null
        
        function onConnectionStateChanged(deviceId, state, hostInfo) {

            // If connection is established, ensure the window is shown
            if (state === "connected") {
                var window = root.controlWindowFor(deviceId)
                if (window && window.connectionModel.deviceIdAt(window.currentTabIndex) === deviceId)
                    root.focusControlWindow(window, deviceId)
            }
        }
    }
    
    // Toast for error messages
    QDToast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 50
        z: 9999
    }
    
}
