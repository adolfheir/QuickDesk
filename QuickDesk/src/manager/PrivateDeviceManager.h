// Copyright 2026 QuickDesk Authors
#pragma once

#include <functional>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QProcess>
#include <QTimer>
#include <QVariantList>

namespace quickdesk {

class HostManager;
class ServerManager;

class PrivateDeviceManager : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool configured READ configured NOTIFY configurationChanged)
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)
    Q_PROPERTY(QString status READ status NOTIFY statusChanged)

public:
    explicit PrivateDeviceManager(ServerManager* server,
                                  HostManager* host, QObject* parent = nullptr);

    ~PrivateDeviceManager() override;

    bool configured() const;
    QVariantList devices() const;
    QString status() const { return m_status; }
    QJsonArray directory() const { return m_directory; }
    QString deviceOs(const QString& deviceId) const;
    void start();
    void stop();
    Q_INVOKABLE int sshLoopbackPort() const;
    Q_INVOKABLE void refresh();
    Q_INVOKABLE bool configure(const QString& url, const QString& key, int sshPort);
    void requestConnection(const QString& deviceId,
                           std::function<void(int, const QJsonObject&)> completed);

signals:
    void configurationChanged();
    void devicesChanged();
    void statusChanged();

private:
    QNetworkRequest request(const QString& path) const;
    void configurationUpdated();
    void setStatus(const QString& status);
    void updateThumbnails();
    void publishThumbnail();
    void updateSshRelay();

    ServerManager* m_server;
    HostManager* m_host;
    QNetworkAccessManager m_network;
    QTimer m_refreshTimer;
    QTimer m_thumbnailTimer;
    QString m_status;
    QString m_initialServer;
    QProcess m_sshRelay;
    QString m_sshDeviceId;
    int m_activeSshPort = 0;
    quint64 m_generation = 0;
    bool m_fetching = false;
    bool m_savingConfiguration = false;
    bool m_uploading = false;
    bool m_directoryReady = false;
    QJsonArray m_directory;
    struct Thumbnail {
        QString version;
        QString source;
    };
    QHash<QString, Thumbnail> m_thumbnails;
};

} // namespace quickdesk
