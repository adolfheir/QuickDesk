// Copyright 2026 QuickDesk Authors
#include "PrivateDeviceManager.h"
#include "HostManager.h"
#include "ServerManager.h"
#include "../core/localconfigcenter.h"

#include <QBuffer>
#include <QCoreApplication>
#include <QFileInfo>
#include <QStandardPaths>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QPixmap>
#include <QRegularExpression>
#include <QScopedValueRollback>
#include <utility>
#include <QScreen>

namespace quickdesk {
namespace {

constexpr qsizetype kMaxThumbnailBytes = 128 * 1024;

QString devicePath(const QString& id)
{
    return QStringLiteral("/v1/private/devices/") + QString::fromLatin1(QUrl::toPercentEncoding(id));
}

} // namespace

PrivateDeviceManager::PrivateDeviceManager(ServerManager* server,
                                           HostManager* host, QObject* parent)
    : QObject(parent), m_server(server), m_host(host)
{
    connect(server, &ServerManager::serverUrlChanged,
            this, &PrivateDeviceManager::configurationUpdated);
    connect(&core::LocalConfigCenter::instance(), &core::LocalConfigCenter::signalApiKeyChanged,
            this, &PrivateDeviceManager::configurationUpdated);
    connect(&m_refreshTimer, &QTimer::timeout, this, &PrivateDeviceManager::refresh);
    connect(&m_thumbnailTimer, &QTimer::timeout, this, &PrivateDeviceManager::publishThumbnail);
    connect(host, &HostManager::connectionStatusChanged, this, &PrivateDeviceManager::updateSshRelay);
    connect(host, &HostManager::deviceSecretReady, this, &PrivateDeviceManager::updateSshRelay);
    connect(host, &HostManager::deviceIdChanged, this, &PrivateDeviceManager::updateSshRelay);
    connect(&m_sshRelay, &QProcess::finished, this, [this](int, QProcess::ExitStatus) {
        m_sshRelay.setProcessEnvironment({});
    });
    m_sshRelay.setStandardOutputFile(QProcess::nullDevice());
    m_sshRelay.setStandardErrorFile(QProcess::nullDevice());
}

PrivateDeviceManager::~PrivateDeviceManager()
{
    stop();
    if (m_sshRelay.state() != QProcess::NotRunning)
        m_sshRelay.waitForFinished(1000);
}

bool PrivateDeviceManager::configured() const
{
    const QUrl url(m_server->serverUrl());
    return url.isValid() && url.scheme() == QLatin1String("wss")
        && url.userInfo().isEmpty() && !url.hasQuery() && !url.hasFragment()
        && !url.host().isEmpty() && url.host() != QLatin1String("qdsignaling.quickcoder.cc");
}

QVariantList PrivateDeviceManager::devices() const
{
    QVariantList devices;
    for (const auto& value : m_directory) {
        QVariantMap row = value.toObject().toVariantMap();
        const QString id = row.value("device_id").toString();
        row.insert("is_local", id == m_host->deviceId()
                   && m_server->serverUrl() == m_initialServer);
        row.insert("thumbnail_source", m_thumbnails.value(id).source);
        devices.append(row);
    }
    return devices;
}

QString PrivateDeviceManager::deviceOs(const QString& deviceId) const
{
    for (const auto& value : m_directory) {
        const auto device = value.toObject();
        if (device.value("device_id").toString() == deviceId)
            return device.value("os").toString();
    }
    return {};
}

void PrivateDeviceManager::start()
{
    m_initialServer = m_server->serverUrl();
    connect(m_host, &HostManager::deviceIdChanged, this, &PrivateDeviceManager::devicesChanged);
    m_refreshTimer.start(12000);
    m_thumbnailTimer.start(30000);
    refresh();
}

void PrivateDeviceManager::stop()
{
    ++m_generation;
    m_fetching = false;
    m_directoryReady = false;
    m_refreshTimer.stop();
    m_thumbnailTimer.stop();
    updateSshRelay();
}

int PrivateDeviceManager::sshLoopbackPort() const
{
    return core::LocalConfigCenter::instance().privateSshLoopbackPort();
}

bool PrivateDeviceManager::configure(const QString& address, const QString& key, int sshPort)
{
    QString input = address.trimmed();
    if (!input.isEmpty() && !input.contains(QStringLiteral("://")))
        input.prepend(QStringLiteral("wss://"));
    QUrl url(input, QUrl::StrictMode);
    if (url.scheme() == QLatin1String("https")) url.setScheme(QStringLiteral("wss"));
    if (!url.isValid() || url.scheme() != QLatin1String("wss") || url.host().isEmpty()
        || url.host() == QLatin1String("qdsignaling.quickcoder.cc")
        || !url.userInfo().isEmpty() || url.hasQuery() || url.hasFragment()
        || (!url.path().isEmpty() && url.path() != QLatin1String("/")) || key.trimmed().isEmpty()
        || sshPort < 0 || sshPort > 65535)
        return false;
    url.setPath({});
    auto& config = core::LocalConfigCenter::instance();
    const auto server = url.toString();
    const auto apiKey = key.trimmed();
    if (m_server->serverUrl() == server && config.apiKey() == apiKey && sshLoopbackPort() == sshPort)
        return true;
    {
        QScopedValueRollback saving(m_savingConfiguration, true);
        m_server->setServerUrl(server);
        config.setApiKey(apiKey);
        config.setPrivateSshLoopbackPort(sshPort);
    }
    configurationUpdated();
    return true;
}

void PrivateDeviceManager::configurationUpdated()
{
    if (m_savingConfiguration) return;
    ++m_generation;
    m_fetching = false;
    m_directoryReady = false;
    updateSshRelay();
    m_directory = {};
    m_thumbnails.clear();
    setStatus({});
    emit configurationChanged();
    emit devicesChanged();
    refresh();
}

QNetworkRequest PrivateDeviceManager::request(const QString& path) const
{
    QUrl url(m_server->serverUrl());
    url.setScheme("https");
    url.setPath(path);
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setTransferTimeout(10000);
    const auto key = core::LocalConfigCenter::instance().apiKey();
    if (!key.isEmpty()) request.setRawHeader("X-API-Key", key.toUtf8());
    return request;
}

void PrivateDeviceManager::setStatus(const QString& status)
{
    if (m_status == status) return;
    m_status = status;
    emit statusChanged();
}

void PrivateDeviceManager::refresh()
{
    if (!configured() || m_fetching || m_savingConfiguration) return;
    m_fetching = true;
    const auto generation = m_generation;
    auto* reply = m_network.get(request(QStringLiteral("/v1/private/devices")));
    connect(reply, &QNetworkReply::finished, this, [this, reply, generation] {
        reply->deleteLater();
        if (generation != m_generation) return;
        m_fetching = false;
        const auto status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto devices = QJsonDocument::fromJson(reply->readAll()).object().value("devices");
        if (status != 200 || !devices.isArray()) {
            if (status == 401 || status == 403 || status == 404) {
                m_directoryReady = false;
                updateSshRelay();
            }
            m_directory = {};
            m_thumbnails.clear();
            emit devicesChanged();
            if (status == 401 || status == 403)
                setStatus(tr("请核对服务器密码。"));
            else if (status == 404)
                setStatus(tr("请在信令服务器启用私有设备目录。"));
            else
                setStatus(tr("无法读取设备列表，请检查服务器连接。"));
            return;
        }
        const bool firstLoad = !m_directoryReady;
        m_directoryReady = true;
        setStatus({});
        const auto next = devices.toArray();
        const bool changed = m_directory != next;
        if (changed) m_directory = next;
        updateThumbnails();
        if (changed) emit devicesChanged();
        if (firstLoad) publishThumbnail();
        updateSshRelay();
    });
}

void PrivateDeviceManager::updateThumbnails()
{
    // A removed or expired thumbnail should never survive a directory refresh.
    auto old = std::move(m_thumbnails);
    m_thumbnails.clear();
    const auto generation = m_generation;
    for (const auto& value : m_directory) {
        const auto device = value.toObject();
        const auto id = device.value("device_id").toString();
        const auto version = device.value("thumbnail_updated_at").toString();
        if (id.isEmpty() || version.isEmpty() || !device.value("online").toBool()) continue;
        const auto previous = old.value(id);
        m_thumbnails.insert(id, {version, previous.source});
        if (previous.version == version && !previous.source.isEmpty()) continue;
        auto* reply = m_network.get(request(devicePath(id) + QStringLiteral("/thumbnail")));
        connect(reply, &QNetworkReply::finished, this, [this, reply, generation, id, version] {
            reply->deleteLater();
            if (generation != m_generation) return;
            auto entry = m_thumbnails.find(id);
            if (entry == m_thumbnails.end() || entry->version != version) return;
            const auto data = reply->read(kMaxThumbnailBytes + 1);
            if (reply->error() == QNetworkReply::NoError && !data.isEmpty()
                && data.size() <= kMaxThumbnailBytes) {
                entry->source = QStringLiteral("data:image/jpeg;base64,")
                              + QString::fromLatin1(data.toBase64());
                emit devicesChanged();
            }
        });
    }
}

void PrivateDeviceManager::publishThumbnail()
{
    if (!m_directoryReady || m_uploading || m_server->serverUrl() != m_initialServer
        || !m_host->isConnected() || m_host->deviceId().isEmpty() || m_host->deviceSecret().isEmpty())
        return;
    auto* screen = QGuiApplication::primaryScreen();
    if (!screen) return;
    const auto image = screen->grabWindow(0).scaled(512, 512, Qt::KeepAspectRatio,
                                                   Qt::SmoothTransformation);
    if (image.isNull()) return;
    QByteArray bytes;
    QBuffer buffer(&bytes);
    if (!buffer.open(QIODevice::WriteOnly) || !image.save(&buffer, "JPEG", 65)
        || bytes.size() > kMaxThumbnailBytes) return;
    auto upload = request(devicePath(m_host->deviceId()) + QStringLiteral("/thumbnail"));
    upload.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("image/jpeg"));
    upload.setRawHeader("Authorization", "Bearer " + m_host->deviceSecret().toUtf8());
    m_uploading = true;
    auto* reply = m_network.put(upload, bytes);
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        m_uploading = false;
    });
}

void PrivateDeviceManager::updateSshRelay()
{
    const auto port = sshLoopbackPort();
    const auto id = m_host->deviceId();
    const auto key = core::LocalConfigCenter::instance().apiKey();
    const auto secret = m_host->deviceSecret();
    const bool ready = m_directoryReady && m_host->isConnected() && port > 0
        && m_initialServer == m_server->serverUrl() && !id.isEmpty() && !key.isEmpty() && !secret.isEmpty();

    if (m_sshRelay.state() != QProcess::NotRunning) {
        if (!ready || id != m_sshDeviceId || port != m_activeSshPort)
            m_sshRelay.kill();
        return;
    }
    if (!ready) return;
#ifdef Q_OS_WIN
    const QString name = QStringLiteral("quickdesk-ssh.exe");
#else
    const QString name = QStringLiteral("quickdesk-ssh");
#endif
    QString executable = QCoreApplication::applicationDirPath() + QLatin1Char('/') + name;
    if (!QFileInfo(executable).isExecutable())
        executable = QStandardPaths::findExecutable(name);
    if (executable.isEmpty()) return;

    auto environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("QD_SSH_API_KEY"), key);
    environment.insert(QStringLiteral("QD_SSH_DEVICE_SECRET"), secret);
    m_sshRelay.setProcessEnvironment(environment);
    m_sshDeviceId = id;
    m_activeSshPort = port;
    m_sshRelay.start(executable, {"host", "--server", m_server->serverUrl(),
                                 "--device-id", id, "--local-port", QString::number(port)});
}

void PrivateDeviceManager::requestConnection(const QString& deviceId,
                                              std::function<void(int, const QJsonObject&)> completed)
{
    static const QRegularExpression validId(QStringLiteral("^[0-9]{9}$"));
    if (!configured() || !validId.match(deviceId).hasMatch()) {
        completed(400, {});
        return;
    }
    const auto generation = m_generation;
    auto* reply = m_network.post(request(devicePath(deviceId) + QStringLiteral("/connect")),
                                 QByteArray());
    connect(reply, &QNetworkReply::finished, this, [this, reply, generation, completed] {
        reply->deleteLater();
        const auto status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        completed(generation == m_generation ? status : 409,
                  generation == m_generation ? QJsonDocument::fromJson(reply->readAll()).object()
                                             : QJsonObject());
    });
}

} // namespace quickdesk
