import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QuickDesk 1.0

import "../component"

Item {
    id: page
    required property var mainController
    readonly property var directory: mainController.privateDeviceManager
    readonly property var connectionPrompts: [
        { label: qsTr("连接"), task: qsTr("连接成功后告诉我。") },
        { label: qsTr("截图"), task: qsTr("连接成功后调用 screenshot，向我展示当前远程桌面的截图。") },
        { label: qsTr("系统信息"), task: qsTr("连接成功后调用 skill_list_tools。如果有 get_system_info，用 skill_exec 调用（tool 为 get_system_info，args 为 {}）并总结系统信息。工具不可用时告诉我。") }
    ]
    property string pendingDevice: ""
    signal connectionFailed(string message)
    signal configurationSaved(bool restartRequired)
    signal copied(string message)

    function copyConnectionPrompt(deviceId, task) {
        const args = JSON.stringify({
            device_id: deviceId,
            server_url: page.mainController.serverManager.serverUrl
        })
        const connect = qsTr("请用控制端电脑上的本地 stdio QuickDesk MCP 连接指定设备。控制端 QuickDesk 应已配置相同的信令服务器。调用 connect_device，参数为 %1。").arg(args)
        const wait = qsTr("用返回的 deviceId 作为后续工具的 device_id。先用 get_connection_info 查看 rtcState，如果尚未连接，用 wait_for_connection_state 等待 state 为 connected。连接失败时报告原因。")
        page.mainController.copyToClipboard(connect + "\n" + wait + "\n" + task)
        page.copied(qsTr("连接提示词已复制"))
    }

    ConfigViewModel {
        id: configViewModel
    }

    Connections {
        target: page.mainController.clientManager
        function onConnectionAdded(deviceId) {
            if (deviceId === page.pendingDevice)
                page.pendingDevice = "";
        }
        function onErrorOccurred(deviceId, code, message) {
            if (deviceId !== page.pendingDevice)
                return;
            page.pendingDevice = "";
            page.connectionFailed(message);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 24
        spacing: 16

        RowLayout {
            Layout.fillWidth: true

            Label {
                text: qsTr("设备")
                color: Theme.text
                font.pixelSize: 24
                font.bold: true
                Layout.fillWidth: true
            }

            Button {
                text: qsTr("服务器设置")
                onClicked: {
                    serverUrl.text = page.directory.configured ? page.mainController.serverManager.serverUrl : "";
                    apiKey.text = page.directory.configured ? configViewModel.apiKey : "";
                    sshPort.value = page.directory.sshLoopbackPort();
                    settings.open();
                }
            }
        }

        Label {
            Layout.fillWidth: true
            color: Theme.textSecondary
            text: !page.directory.configured ? qsTr("请配置私有信令服务器。")
                 : page.directory.status || page.mainController.serverManager.serverUrl
            wrapMode: Text.Wrap
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            GridView {
                id: grid
                anchors.fill: parent
                clip: true
                cellWidth: width / Math.max(1, Math.floor(width / 240))
                cellHeight: 236
                model: page.directory.devices
                boundsBehavior: Flickable.StopAtBounds

                delegate: Item {
                    id: card
                    required property var modelData
                    readonly property string deviceId: modelData.device_id
                    width: grid.cellWidth - 12
                    height: grid.cellHeight - 12

                    AbstractButton {
                        id: connectButton
                        anchors.fill: parent
                        enabled: card.modelData.online && !card.modelData.is_local && page.pendingDevice === ""
                        hoverEnabled: true
                        Accessible.name: nameLabel.text + " #" + card.deviceId + " " + statusLabel.text
                        onClicked: {
                            const state = page.mainController.clientManager.getConnectionRtcState(card.deviceId);
                            page.pendingDevice = card.deviceId;
                            if (!page.mainController.connectToPrivateHost(card.deviceId)) {
                                page.pendingDevice = "";
                                page.connectionFailed(qsTr("无法连接设备 #%1。").arg(card.deviceId));
                            } else if (state !== RtcStatus.Failed && state !== RtcStatus.Disconnected) {
                                page.pendingDevice = "";
                            }
                        }

                        background: Rectangle {
                            radius: 10
                            color: connectButton.hovered ? Theme.surfaceHover : Theme.surface
                            border.color: connectButton.activeFocus ? Theme.primary : Theme.border
                        }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 4

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: Theme.background
                            radius: 7
                            clip: true

                            Image {
                                id: preview
                                anchors.fill: parent
                                source: card.modelData.thumbnail_source || ""
                                fillMode: Image.PreserveAspectFit
                                cache: false
                            }

                            Label {
                                anchors.centerIn: parent
                                visible: preview.status !== Image.Ready
                                text: qsTr("暂无缩略图")
                                color: Theme.textSecondary
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true

                            Label {
                                id: nameLabel
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                color: Theme.text
                                font.bold: true
                                text: card.modelData.display_name || card.modelData.os || qsTr("设备")
                            }

                            QDButton {
                                text: qsTr("复制 SSH 命令")
                                buttonType: QDButton.Type.Ghost
                                implicitWidth: contentItem.implicitWidth + leftPadding + rightPadding
                                implicitHeight: 26
                                leftPadding: 6
                                rightPadding: 6
                                enabled: page.directory.configured && card.deviceId !== ""
                                Accessible.name: qsTr("复制设备 #%1 的 SSH 命令").arg(card.deviceId)
                                onClicked: {
                                    if (page.mainController.copySshCommand(card.deviceId))
                                        page.copied(qsTr("SSH 命令已复制"))
                                    else
                                        page.connectionFailed(qsTr("无法复制 SSH 命令，请确认已安装 QuickDesk SSH 助手。"))
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true

                            QDButton {
                                text: "#" + card.deviceId
                                buttonType: QDButton.Type.Ghost
                                iconText: FluentIconGlyph.copyGlyph
                                iconSize: Theme.iconSizeSmall
                                implicitHeight: 26
                                leftPadding: 6
                                rightPadding: 6
                                Accessible.name: qsTr("复制设备 ID %1").arg(card.deviceId)
                                ToolTip.visible: hovered
                                ToolTip.text: Accessible.name
                                ToolTip.delay: 500
                                onClicked: {
                                    page.mainController.copyToClipboard(card.deviceId)
                                    page.copied(qsTr("设备 ID 已复制"))
                                }
                            }

                            Label {
                                id: statusLabel
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                color: Theme.textSecondary
                                text: card.modelData.is_local ? qsTr("本机") : page.pendingDevice === card.deviceId ? qsTr("连接中…") : card.modelData.online ? qsTr("在线") : qsTr("离线")
                            }
                        }

                        Label {
                            text: qsTr("复制提示词")
                            color: Theme.textSecondary
                            font.pixelSize: Theme.fontSizeSmall
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            enabled: page.directory.configured && card.deviceId !== ""

                            Repeater {
                                model: page.connectionPrompts

                                delegate: QDButton {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitWidth: contentItem.implicitWidth + leftPadding + rightPadding
                                    implicitHeight: 28
                                    leftPadding: 6
                                    rightPadding: 6
                                    text: modelData.label
                                    buttonType: QDButton.Type.Ghost
                                    Accessible.name: qsTr("复制「%1」提示词").arg(text)
                                    ToolTip.visible: hovered
                                    ToolTip.text: Accessible.name
                                    ToolTip.delay: 500
                                    onClicked: page.copyConnectionPrompt(card.deviceId, modelData.task)
                                }
                            }
                        }
                    }
                }
            }

            Label {
                anchors.centerIn: parent
                visible: page.directory.configured && grid.count === 0 && page.directory.status === ""
                text: qsTr("暂无设备")
                color: Theme.textSecondary
            }
        }
    }

    Dialog {
        id: settings
        anchors.centerIn: parent
        width: Math.min(460, page.width - 48)
        modal: true
        focus: true
        title: qsTr("服务器设置")
        standardButtons: Dialog.NoButton

        ColumnLayout {
            anchors.fill: parent

            Label {
                text: qsTr("信令服务器地址")
            }

            TextField {
                id: serverUrl
                Layout.fillWidth: true
                placeholderText: "wss://"
                selectByMouse: true
            }

            Label {
                text: qsTr("服务器密码")
            }

            TextField {
                id: apiKey
                Layout.fillWidth: true
                echoMode: TextInput.Password
            }

            Label {
                text: qsTr("SSH 回环端口（0 为关闭）")
                Layout.fillWidth: true
                wrapMode: Text.Wrap
            }

            SpinBox {
                id: sshPort
                Layout.fillWidth: true
                from: 0
                to: 65535
                editable: true
                textFromValue: function(value) { return value.toString(); }
            }

            DialogButtonBox {
                Layout.fillWidth: true
                Button {
                    text: qsTr("取消")
                    DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
                }

                Button {
                    text: qsTr("保存")
                    DialogButtonBox.buttonRole: DialogButtonBox.AcceptRole
                }

                onRejected: settings.reject()
                onAccepted: {
                    const restartRequired = serverUrl.text.trim() !== page.mainController.serverManager.serverUrl
                                         || apiKey.text.trim() !== configViewModel.apiKey
                    if (!page.directory.configure(serverUrl.text, apiKey.text, sshPort.value)) {
                        page.connectionFailed(qsTr("请输入服务器地址和密码。"));
                        return;
                    }
                    settings.accept();
                    page.configurationSaved(restartRequired);
                }
            }
        }
    }
}
