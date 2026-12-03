import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QuickDesk 1.0

import "../component"

Item {
    id: page
    required property var mainController
    readonly property var directory: mainController.privateDeviceManager
    property string pendingDevice: ""
    signal connectionFailed(string message)
    signal configurationSaved(bool restartRequired)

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
                cellHeight: 190
                model: page.directory.devices
                boundsBehavior: Flickable.StopAtBounds

                delegate: AbstractButton {
                    id: card
                    required property var modelData
                    readonly property string deviceId: modelData.device_id
                    width: grid.cellWidth - 12
                    height: grid.cellHeight - 12
                    enabled: modelData.online && !modelData.is_local && page.pendingDevice === ""
                    hoverEnabled: true
                    Accessible.name: nameLabel.text + " " + statusLabel.text
                    onClicked: {
                        const state = page.mainController.clientManager.getConnectionRtcState(deviceId);
                        page.pendingDevice = deviceId;
                        if (!page.mainController.connectToPrivateHost(deviceId)) {
                            page.pendingDevice = "";
                            page.connectionFailed(qsTr("无法连接设备 #%1。").arg(deviceId));
                        } else if (state !== RtcStatus.Failed && state !== RtcStatus.Disconnected) {
                            page.pendingDevice = "";
                        }
                    }

                    background: Rectangle {
                        radius: 10
                        color: card.hovered ? Theme.surfaceHover : Theme.surface
                        border.color: card.activeFocus ? Theme.primary : Theme.border
                    }

                    contentItem: ColumnLayout {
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

                        Label {
                            id: nameLabel
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            color: Theme.text
                            font.bold: true
                            text: card.modelData.display_name || card.modelData.os || qsTr("设备")
                        }

                        Label {
                            id: statusLabel
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            color: Theme.textSecondary
                            text: "#" + card.deviceId + " · " + (card.modelData.is_local ? qsTr("本机") : page.pendingDevice === card.deviceId ? qsTr("连接中…") : card.modelData.online ? qsTr("在线") : qsTr("离线"))
                        }
                    }
                    padding: 8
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
                text: qsTr("服务器 API Key")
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
                        page.connectionFailed(qsTr("请输入以 wss:// 开头的服务器地址和 API Key。"));
                        return;
                    }
                    settings.accept();
                    page.configurationSaved(restartRequired);
                }
            }
        }
    }
}
